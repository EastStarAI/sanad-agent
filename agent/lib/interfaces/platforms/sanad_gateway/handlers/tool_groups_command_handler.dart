import 'package:sanad_agent/capabilities/mcp/mcp_server_config.dart';
import 'package:sanad_agent/capabilities/models/local_tool_spec.dart';
import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy.dart';
import 'package:sanad_agent/capabilities/permissions/workspace_policy_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';

import 'support/agent_event_envelope.dart';

/// Resolves the workspace security policy that governs a tool root.
///
/// Narrower than [WorkspacePolicyStore] so the daemon composition can supply
/// its store and a test can answer without constructing the database-backed
/// one.
typedef WorkspaceToolPolicyResolver =
    Future<EffectiveWorkspacePolicy?> Function(String root);

/// Handles the tool-control surface: the group inventory with its effective
/// state in one scope, and the scoped writes the Capabilities pages send.
///
/// Group membership is derived here from the live tool classification, so the
/// Client never maintains a second list of tools. Two documents are projected
/// side by side: the agent-level baseline and the workspace narrowing. A
/// workspace can only take capability away, so a group the baseline switched
/// off is reported `locked` there instead of offering an override.
class ToolGroupsCommandHandler {
  ToolGroupsCommandHandler({
    required LocalWorkspaceRuntimeService runtimeService,
    ToolGroupStore? store,
    WorkspaceToolPolicyResolver? resolveWorkspacePolicy,
  }) : _runtimeService = runtimeService,
       _store = store ?? ToolGroupStore(),
       _resolveWorkspacePolicy = resolveWorkspacePolicy;

  final LocalWorkspaceRuntimeService _runtimeService;
  final ToolGroupStore _store;
  final WorkspaceToolPolicyResolver? _resolveWorkspacePolicy;

  Future<Map<String, dynamic>> buildGroupsEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final authority = _authority(event);
    final scope = _scope(event.payload);
    final workspace = await _resolveWorkspace(event.payload);
    final global = await _store.readGlobalPolicy();
    final local = scope == ToolControlScope.workspace
        ? await _store.readWorkspacePolicy(workspace.path)
        : ToolGroupPolicy.empty;
    final projection = await _project(
      scope: scope,
      workspace: workspace,
      global: global,
      local: local,
      canWrite: _canWrite(authority, scope, workspace, global, local),
      owner: authority.isOwner,
    );
    return buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.toolsGroupsResult,
        payload: {'request_id': requestId, ...projection},
      ),
    );
  }

  Future<Map<String, dynamic>> buildSetGroupEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final authority = _authority(event);
    final rawGroupId = event.payload['group_id'];
    final groupId = rawGroupId is String ? rawGroupId.trim() : '';
    final enabled = event.payload['enabled'];
    if (groupId.isEmpty || enabled is! bool) {
      return _error(
        requestId,
        'invalid_request',
        'group_id and a boolean enabled value are required.',
      );
    }
    if (!authority.isOwner) {
      return _error(
        requestId,
        'forbidden',
        'Changing tool controls requires a device owner turn.',
      );
    }
    final scope = _scope(event.payload);
    final workspace = await _resolveWorkspace(event.payload);
    if (scope == ToolControlScope.workspace && workspace.path == null) {
      return _error(
        requestId,
        'workspace_required',
        'Tool controls are stored per workspace, so a workspace is required.',
      );
    }
    final toolId = _optional(event.payload['tool_id']);
    final skillId = _optional(event.payload['skill_id']);
    final connectorId = _optional(event.payload['connector_id']);
    if (skillId != null && (toolId != null || connectorId != null)) {
      return _error(
        requestId,
        'invalid_request',
        'skill_id cannot be combined with tool_id or connector_id.',
      );
    }
    // A connector tool is the only two-field target: it is addressed by its
    // connector and its raw tool name together, because a tool name alone is
    // ambiguous across connectors.
    final target = connectorId != null && toolId != null
        ? ToolControlTarget.connectorTool
        : toolId != null
        ? ToolControlTarget.tool
        : skillId != null
        ? ToolControlTarget.skill
        : connectorId != null
        ? ToolControlTarget.connector
        : ToolControlTarget.group;
    final targetId = switch (target) {
      ToolControlTarget.group => groupId,
      ToolControlTarget.tool => toolId!,
      ToolControlTarget.skill => skillId!,
      ToolControlTarget.connector => connectorId!,
      ToolControlTarget.connectorTool => toolId!,
    };
    if (target == ToolControlTarget.connectorTool) {
      if (groupId != ToolGroups.connectorGroupId(connectorId!)) {
        return _error(
          requestId,
          'invalid_request',
          'A connector tool is addressed under its own connector group.',
        );
      }
      final refusal = await _refuseConnectorToolWrite(
        requestId,
        connectorId: connectorId,
        toolId: targetId,
        workspacePath: workspace.path,
      );
      if (refusal != null) return refusal;
    }
    try {
      await _store.setControl(
        target: target,
        id: targetId,
        enabled: enabled,
        scope: scope,
        workspacePath: workspace.path,
        groupId: groupId,
        connectorId: connectorId,
      );
    } on UnknownToolGroupException {
      return _error(
        requestId,
        'unsupported_group',
        'This Agent does not classify that tool group.',
      );
    } on ToolGroupNotSplittableException {
      return _error(
        requestId,
        'group_not_splittable',
        'That group is controlled as one switch; its tools are not editable '
            'individually.',
      );
    } on ToolGroupLockedException {
      return _error(
        requestId,
        'locked_by_global',
        'That capability is turned off globally, so a workspace cannot turn '
            'it on.',
      );
    } on ToolGroupDocumentException {
      return _error(
        requestId,
        'unsupported_document',
        'The stored tool settings were written by a newer Agent.',
      );
    } on ArgumentError {
      return _error(
        requestId,
        'invalid_request',
        'The tool control request is incomplete.',
      );
    } catch (_) {
      return _error(
        requestId,
        'write_failed',
        'The tool setting could not be saved.',
      );
    }

    final global = await _store.readGlobalPolicy();
    final local = scope == ToolControlScope.workspace
        ? await _store.readWorkspacePolicy(workspace.path)
        : ToolGroupPolicy.empty;
    final projection = await _project(
      scope: scope,
      workspace: workspace,
      global: global,
      local: local,
      canWrite: true,
      owner: authority.isOwner,
    );
    return buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.toolsSetGroupResult,
        payload: {
          'request_id': requestId,
          'group_id': groupId,
          'target': target.name,
          'target_id': targetId,
          'connector_id': ?connectorId,
          if (target == ToolControlTarget.connectorTool) 'tool_id': targetId,
          'enabled': enabled,
          ...projection,
        },
      ),
    );
  }

  /// The readable projection of one scope.
  ///
  /// Membership starts from the declared built-in inventory and then follows
  /// the live sources this gateway holds without a turn: installed skills. A
  /// connector tool is not an agent-group member; [_connectorEntries] reports
  /// its connector and the connector group carries that connector's own state.
  /// Platform tools are turn-scoped (the connected client sends them with a
  /// turn), so a settings read neither invents them nor folds them into
  /// `other`; `other` stays the catch-all for a live agent specification this
  /// build cannot place. `host_capability_discovery` is counted only where the
  /// catalog can actually offer it: a resolved workspace turn by a device owner
  /// whose workspace policy leaves discovery present and whose shell does not
  /// already reach the host `PATH`.
  Future<Map<String, dynamic>> _project({
    required ToolControlScope scope,
    required _WorkspaceTarget workspace,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required bool canWrite,
    required bool owner,
  }) async {
    final effective = global.narrowedBy(local);
    final skills = await _skillEntries(workspace.id);
    final servers = await _connectorEntries(workspace.path);
    final isWorkspace = scope == ToolControlScope.workspace;
    final hostDiscoveryAvailable = await _hostDiscoveryAvailable(
      workspacePath: workspace.path,
      owner: owner,
      policy: effective,
    );

    return {
      'scope': scope.name,
      'workspace_id': workspace.id,
      'version': ToolGroupPolicy.schemaVersion,
      'fail_closed': isWorkspace ? local.failClosed : global.failClosed,
      'global_fail_closed': global.failClosed,
      'unresolved_groups': _unresolved(global, local),
      'can_write': canWrite,
      'groups': [
        for (final group in ToolGroups.catalog)
          ?_projectGroup(
            group: group,
            global: global,
            local: local,
            effective: effective,
            workspaceScope: isWorkspace,
            skills: skills,
            hostDiscoveryAvailable: hostDiscoveryAvailable,
          ),
      ],
      'connectors': [
        for (final server in servers)
          _projectConnector(
            server: server,
            global: global,
            local: local,
            effective: effective,
            workspaceScope: isWorkspace,
          ),
      ],
      'skills': [
        for (final skill in skills)
          _projectSkill(
            name: skill.name,
            global: global,
            local: local,
            workspaceScope: isWorkspace,
          ),
      ],
    };
  }

  /// Projects one group, or `null` when it has no members in this scope.
  ///
  /// An empty group has no tool to control, so the surface omits it instead of
  /// drawing a "0 tools" row. `other` therefore appears only when a live
  /// unclassified agent tool gives it a member; its default-on policy is
  /// unchanged whenever it is shown.
  Map<String, dynamic>? _projectGroup({
    required ToolGroupDefinition group,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required ToolGroupPolicy effective,
    required bool workspaceScope,
    required List<_SkillEntry> skills,
    required bool hostDiscoveryAvailable,
  }) {
    final memberIds = <String>{
      for (final entry in ToolGroups.declaredTools.entries)
        if (ToolGroups.groupIdForSpec(
              ToolGroups.declaredSpec(entry.key, entry.value),
            ) ==
            group.id)
          entry.key,
      if (group.id == ToolGroups.skills)
        for (final skill in skills) skill.name,
    };
    if (group.id == ToolGroups.hostPlatform && !hostDiscoveryAvailable) {
      memberIds.remove('host_capability_discovery');
    }
    if (memberIds.isEmpty) return null;
    final skillMembers = group.id == ToolGroups.skills
        ? skills.map((skill) => skill.name).toSet()
        : const <String>{};
    final tools = <Map<String, dynamic>>[
      for (final id in memberIds)
        _projectTool(
          group: group,
          id: id,
          // A member of the skills group is either the skill-load tool or one
          // installed skill, and the write target differs between them.
          kind: skillMembers.contains(id)
              ? ToolControlTarget.skill
              : ToolControlTarget.tool,
          global: global,
          local: local,
          workspaceScope: workspaceScope,
        ),
    ];
    final globalEnabled = global.isGroupEnabled(group.id);
    final localEnabled = local.isGroupEnabled(group.id);
    return {
      'id': group.id,
      'kind': group.kind.wire,
      'copy_key': group.copyKey,
      'title': group.title,
      'description': group.description,
      'tool_count': memberIds.length,
      'enabled': effective.isGroupEnabled(group.id),
      'global_enabled': globalEnabled,
      'workspace_enabled': localEnabled,
      'locked': workspaceScope && !globalEnabled,
      'tools': tools,
    };
  }

  Map<String, dynamic> _projectTool({
    required ToolGroupDefinition group,
    required String id,
    required ToolControlTarget kind,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required bool workspaceScope,
  }) {
    final globalEnabled =
        global.isGroupEnabled(group.id) &&
        (group.isAllTogether ||
            (kind == ToolControlTarget.skill
                ? global.isSkillKeyEnabled(id)
                : global.isToolKeyEnabled(id)));
    final localEnabled =
        local.isGroupEnabled(group.id) &&
        (group.isAllTogether ||
            (kind == ToolControlTarget.skill
                ? local.isSkillKeyEnabled(id)
                : local.isToolKeyEnabled(id)));
    return {
      'id': id,
      'kind': kind.name,
      'enabled': globalEnabled && localEnabled,
      'global_enabled': globalEnabled,
      'workspace_enabled': localEnabled,
      'locked': workspaceScope && !globalEnabled,
      'editable': !group.isAllTogether,
    };
  }

  Map<String, dynamic> _projectConnector({
    required _ConnectorEntry server,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required ToolGroupPolicy effective,
    required bool workspaceScope,
  }) {
    final globalEnabled =
        server.ownerEnabled && global.isConnectorEnabled(server.name);
    final localEnabled = local.isConnectorEnabled(server.name);
    final tools = _projectConnectorTools(
      server: server,
      global: global,
      local: local,
      effective: effective,
      workspaceScope: workspaceScope,
    );
    return {
      'id': ToolGroups.connectorGroupId(server.name),
      'name': server.name,
      'enabled': globalEnabled && localEnabled,
      'global_enabled': globalEnabled,
      'workspace_enabled': localEnabled,
      'locked': workspaceScope && !globalEnabled,
      'owner_enabled': server.ownerEnabled,
      'tool_count': tools.length,
      // False when this connector's tools were never discovered in this
      // workspace; the surface asks the existing inspection path then.
      'tools_known': server.cachedTools != null,
      'tools': tools,
    };
  }

  /// One switch per connector tool, from state the Agent owns.
  ///
  /// The names come from the tool-specs cache when this connector was already
  /// inspected, and always from the connector's own excluded tools and the
  /// stored narrowing, so a remembered decision stays visible and reversible.
  /// Nothing here connects: the cache is read, never filled.
  List<Map<String, dynamic>> _projectConnectorTools({
    required _ConnectorEntry server,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required ToolGroupPolicy effective,
    required bool workspaceScope,
  }) {
    final cached = server.cachedTools;
    final names =
        <String>{
            if (cached != null)
              for (final spec in cached)
                ToolGroups.connectorToolName(spec) ?? spec.name,
            ...server.config.disabledTools,
            ...effective.connectorToolKeys(server.name),
          }.where((name) => name.isNotEmpty).toList()
          ..sort();
    return [
      for (final name in names)
        _projectConnectorTool(
          server: server,
          name: name,
          global: global,
          local: local,
          workspaceScope: workspaceScope,
        ),
    ];
  }

  Map<String, dynamic> _projectConnectorTool({
    required _ConnectorEntry server,
    required String name,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required bool workspaceScope,
  }) {
    // The connector's configuration is an independent gate: a disabled or
    // unselected tool stays off and is never toggled by this surface.
    final configEnabled = server.config.isToolSelected(name);
    final globalEnabled =
        server.ownerEnabled &&
        global.isConnectorEnabled(server.name) &&
        configEnabled &&
        global.isConnectorToolKeyEnabled(server.name, name);
    final workspaceEnabled =
        local.isConnectorEnabled(server.name) &&
        local.isConnectorToolKeyEnabled(server.name, name);
    return {
      'id': name,
      'kind': 'connector_tool',
      'enabled': globalEnabled && workspaceEnabled,
      'global_enabled': globalEnabled,
      'workspace_enabled': workspaceEnabled,
      'locked': !configEnabled || (workspaceScope && !globalEnabled),
      'editable': configEnabled,
      'config_enabled': configEnabled,
    };
  }

  Map<String, dynamic> _projectSkill({
    required String name,
    required ToolGroupPolicy global,
    required ToolGroupPolicy local,
    required bool workspaceScope,
  }) {
    final globalEnabled =
        global.isGroupEnabled(ToolGroups.skills) &&
        global.isSkillKeyEnabled(name);
    final localEnabled =
        local.isGroupEnabled(ToolGroups.skills) && local.isSkillKeyEnabled(name);
    return {
      'id': name,
      'enabled': globalEnabled && localEnabled,
      'global_enabled': globalEnabled,
      'workspace_enabled': localEnabled,
      'locked': workspaceScope && !globalEnabled,
    };
  }

  Future<bool> _hostDiscoveryAvailable({
    required String? workspacePath,
    required bool owner,
    required ToolGroupPolicy policy,
  }) async {
    if (workspacePath == null || !owner) return false;
    final resolve = _resolveWorkspacePolicy;
    if (resolve == null) return false;
    final EffectiveWorkspacePolicy? security;
    try {
      security = await resolve(workspacePath);
    } catch (_) {
      // A policy that cannot be read cannot prove the tool is offered.
      return false;
    }
    if (security == null) return false;
    final hasHostShell = policy.allowsSpec(
      ToolGroups.declaredSpec('shell_execute', 'shell_execution'),
    );
    return HostDiscoveryPolicy.isToolPresent(
      policy: security.policy.hostDiscoveryPolicy,
      isOwner: owner,
      hasHostPathAccess:
          hasHostShell &&
          security.policy.executionMode == ExecutionMode.direct,
    );
  }

  Future<List<_SkillEntry>> _skillEntries(String workspaceId) async {
    try {
      final report = await _runtimeService.listSkills(
        workspaceId: workspaceId.isEmpty ? null : workspaceId,
      );
      final raw = report['skills'];
      if (raw is! List) return const [];
      return [
        for (final entry in raw)
          if (entry is Map && entry['active'] == true)
            _SkillEntry(name: entry['name']?.toString() ?? '')
          else if (entry is Map && entry['name'] != null)
            _SkillEntry(name: entry['name'].toString()),
      ]..removeWhere((entry) => entry.name.isEmpty);
    } catch (_) {
      // A skills inventory that cannot be read is one empty section, not a
      // reason to fail the whole capability projection.
      return const [];
    }
  }

  Future<List<_ConnectorEntry>> _connectorEntries(String? workspacePath) async {
    try {
      final manager = _runtimeService.mcpRuntimeManager;
      final servers = await manager.listServers(workspacePath: workspacePath);
      return [
        for (final server in servers)
          _ConnectorEntry(
            name: server.name,
            ownerEnabled: server.enabled,
            config: server,
            // A cache read: this projection never opens a connection.
            cachedTools: manager.cachedToolSpecsFor(
              server.name,
              workspacePath: workspacePath,
            ),
          ),
      ];
    } catch (_) {
      return const [];
    }
  }

  /// Refuses a connector-tool write this surface does not own.
  ///
  /// The connector must be configured here, and its own configuration must not
  /// exclude the tool: `enabled`, `disabledTools`, `toolSelection`, credentials,
  /// and OAuth are the connector owner's, so this surface never overrules them.
  Future<Map<String, dynamic>?> _refuseConnectorToolWrite(
    String? requestId, {
    required String connectorId,
    required String toolId,
    required String? workspacePath,
  }) async {
    final servers = await _connectorEntries(workspacePath);
    final server = servers
        .where((entry) => entry.name == connectorId)
        .firstOrNull;
    if (server == null) {
      return _error(
        requestId,
        'invalid_request',
        'That connector is not configured on this device.',
      );
    }
    if (!server.config.isToolSelected(toolId)) {
      return _error(
        requestId,
        'invalid_request',
        'The connector configuration excludes that tool; change it in the '
            'Connectors tab.',
      );
    }
    return null;
  }

  List<String> _unresolved(ToolGroupPolicy global, ToolGroupPolicy local) {
    final ids = {
      ...global.unresolvedGroupIds,
      ...local.unresolvedGroupIds,
    }.toList()..sort();
    return ids;
  }

  bool _canWrite(
    CommandAuthority authority,
    ToolControlScope scope,
    _WorkspaceTarget workspace,
    ToolGroupPolicy global,
    ToolGroupPolicy local,
  ) {
    if (!authority.isOwner) return false;
    if (global.failClosed || local.failClosed) return false;
    if (scope == ToolControlScope.global) return true;
    return workspace.path != null;
  }

  ToolControlScope _scope(Map<String, dynamic> payload) =>
      ToolControlScope.fromWire(payload['scope']);

  String? _optional(Object? value) {
    final text = value?.toString().trim() ?? '';
    return text.isEmpty ? null : text;
  }

  CommandAuthority _authority(CanonicalEvent event) =>
      CommandAuthority.fromStamped(event.payload[CommandAuthority.payloadKey]);

  /// Resolves the workspace of a request: an explicit id first, then a supplied
  /// path. Reading never registers a workspace.
  Future<_WorkspaceTarget> _resolveWorkspace(Map<String, dynamic> payload) async {
    final id = (payload['workspace_id'] as String?)?.trim() ?? '';
    if (id.isNotEmpty) {
      final byId = await _runtimeService.describeWorkspaceById(id);
      final path = byId?['path']?.toString().trim() ?? '';
      return _WorkspaceTarget(id: id, path: path.isEmpty ? null : path);
    }
    final suppliedPath = (payload['workspace_path'] as String?)?.trim() ?? '';
    if (suppliedPath.isEmpty) return const _WorkspaceTarget(id: '', path: null);
    final byPath = await _runtimeService.describeWorkspace(suppliedPath);
    final resolvedId = byPath?['id']?.toString().trim() ?? '';
    return _WorkspaceTarget(
      id: resolvedId.isEmpty ? suppliedPath : resolvedId,
      path: suppliedPath,
    );
  }

  Map<String, dynamic> _error(
    String? requestId,
    String code,
    String message,
  ) => buildAgentEventEnvelope(
    CanonicalEvent(
      type: 'error',
      payload: {
        'request_id': requestId,
        'code': code,
        'message': message,
      },
    ),
  );
}

/// The workspace a tool-control request names, and the folder its settings
/// live beside.
class _WorkspaceTarget {
  const _WorkspaceTarget({required this.id, required this.path});

  final String id;
  final String? path;
}

class _SkillEntry {
  const _SkillEntry({required this.name});

  final String name;
}

class _ConnectorEntry {
  const _ConnectorEntry({
    required this.name,
    required this.ownerEnabled,
    required this.config,
    required this.cachedTools,
  });

  final String name;
  final bool ownerEnabled;
  final McpServerConfig config;

  /// The tools already discovered for this connector in this workspace, or
  /// `null` when it was never inspected here.
  final List<LocalToolSpec>? cachedTools;
}
