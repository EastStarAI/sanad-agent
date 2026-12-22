import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Which document a tool-control read or write addresses.
///
/// `global` is the agent-level baseline stored in the Agent Home; `workspace`
/// is one workspace's narrowing. Effective state is the baseline AND the
/// narrowing, so a workspace can only take capability away.
enum ToolControlScope {
  global,
  workspace;

  static ToolControlScope fromWire(Object? value) {
    for (final scope in values) {
      if (scope.name == value) return scope;
    }
    return workspace;
  }
}

/// How a group's members are controlled, as the Agent reports it.
enum ToolGroupControlKind {
  perTool,
  allTogether;

  static ToolGroupControlKind fromWire(Object? value) =>
      value == 'all_together' ? allTogether : perTool;
}

/// What one member key addresses: an ordinary tool, or an installed skill.
enum ToolGroupMemberKind {
  tool,
  skill;

  static ToolGroupMemberKind fromWire(Object? value) =>
      value == 'skill' ? skill : tool;
}

/// One member key of a group: a tool, or an installed skill under `skills`.
class ToolGroupMemberEntry {
  const ToolGroupMemberEntry({
    required this.id,
    required this.enabled,
    required this.globalEnabled,
    required this.workspaceEnabled,
    required this.locked,
    required this.editable,
    this.kind = ToolGroupMemberKind.tool,
  });

  final String id;

  /// Whether this key is written as a tool or as a skill.
  final ToolGroupMemberKind kind;

  /// Effective state in the inspected scope.
  final bool enabled;

  /// State in the agent-level baseline.
  final bool globalEnabled;

  /// State in the workspace document (true when there is no workspace).
  final bool workspaceEnabled;

  /// True when the baseline has it off, so a workspace cannot turn it on.
  final bool locked;

  /// False for an all-together group, whose members mirror the group switch.
  final bool editable;

  factory ToolGroupMemberEntry.fromJson(Map<String, dynamic> json) =>
      ToolGroupMemberEntry(
        id: json['id']?.toString() ?? '',
        kind: ToolGroupMemberKind.fromWire(json['kind']),
        enabled: json['enabled'] == true,
        globalEnabled: json['global_enabled'] == true,
        workspaceEnabled: json['workspace_enabled'] != false,
        locked: json['locked'] == true,
        editable: json['editable'] != false,
      );
}

/// One agent-owned tool group and its state in the inspected scope.
class ToolGroupEntry {
  const ToolGroupEntry({
    required this.id,
    required this.toolCount,
    required this.enabled,
    this.kind = ToolGroupControlKind.perTool,
    this.copyKey,
    this.title,
    this.description,
    this.globalEnabled = true,
    this.workspaceEnabled = true,
    this.locked = false,
    this.tools = const [],
  });

  /// Locale-independent identity, never derived from a translated label.
  final String id;

  /// How many members the group has.
  final int toolCount;

  /// Effective state in the inspected scope.
  final bool enabled;

  /// Agent-owned control kind.
  final ToolGroupControlKind kind;

  /// Stable localization key for [title] and [description].
  final String? copyKey;

  /// English fallback title from the Agent.
  final String? title;

  /// English fallback description from the Agent.
  final String? description;

  final bool globalEnabled;
  final bool workspaceEnabled;
  final bool locked;

  /// Member keys, projected by the Agent.
  final List<ToolGroupMemberEntry> tools;

  bool get isAllTogether => kind == ToolGroupControlKind.allTogether;

  factory ToolGroupEntry.fromJson(Map<String, dynamic> json) {
    final rawTools = json['tools'];
    return ToolGroupEntry(
      id: json['id']?.toString() ?? '',
      toolCount: json['tool_count'] is int ? json['tool_count'] as int : 0,
      enabled: json['enabled'] == true,
      kind: ToolGroupControlKind.fromWire(json['kind']),
      copyKey: json['copy_key']?.toString(),
      title: json['title']?.toString(),
      description: json['description']?.toString(),
      globalEnabled: json['global_enabled'] != false,
      workspaceEnabled: json['workspace_enabled'] != false,
      locked: json['locked'] == true,
      tools: rawTools is List
          ? [
              for (final tool in rawTools)
                if (tool is Map)
                  ToolGroupMemberEntry.fromJson(
                    Map<String, dynamic>.from(tool),
                  ),
            ]
          : const [],
    );
  }

  ToolGroupEntry copyWith({bool? enabled, bool? workspaceEnabled}) =>
      ToolGroupEntry(
        id: id,
        toolCount: toolCount,
        enabled: enabled ?? this.enabled,
        kind: kind,
        copyKey: copyKey,
        title: title,
        description: description,
        globalEnabled: globalEnabled,
        workspaceEnabled: workspaceEnabled ?? this.workspaceEnabled,
        locked: locked,
        tools: [
          for (final tool in tools)
            if (enabled == null)
              tool
            else
              ToolGroupMemberEntry(
                id: tool.id,
                kind: tool.kind,
                enabled: isAllTogether ? enabled : tool.enabled,
                globalEnabled: tool.globalEnabled,
                workspaceEnabled: tool.workspaceEnabled,
                locked: tool.locked,
                editable: tool.editable,
              ),
        ],
      );
}

/// One connector as the tool-control surface sees it.
class ToolGroupConnectorEntry {
  const ToolGroupConnectorEntry({
    required this.id,
    required this.name,
    required this.enabled,
    required this.globalEnabled,
    required this.workspaceEnabled,
    required this.locked,
    this.ownerEnabled = true,
    this.tools = const [],
    this.toolsKnown = false,
  });

  final String id;
  final String name;
  final bool enabled;
  final bool globalEnabled;
  final bool workspaceEnabled;
  final bool locked;
  final bool ownerEnabled;

  /// One entry per tool this connector exposes, with its two-scope state.
  final List<ToolGroupMemberEntry> tools;

  /// Whether [tools] is the complete discovered list or only what the Agent
  /// already knew (configuration exclusions and stored narrowing).
  final bool toolsKnown;

  factory ToolGroupConnectorEntry.fromJson(Map<String, dynamic> json) {
    final name = json['name']?.toString() ?? '';
    final rawTools = json['tools'];
    return ToolGroupConnectorEntry(
      id: json['id']?.toString() ?? 'connector:$name',
      name: name,
      enabled: json['enabled'] == true,
      globalEnabled: json['global_enabled'] == true,
      workspaceEnabled: json['workspace_enabled'] != false,
      locked: json['locked'] == true,
      ownerEnabled: json['owner_enabled'] != false,
      toolsKnown: json['tools_known'] == true,
      tools: rawTools is List
          ? [
              for (final tool in rawTools)
                if (tool is Map)
                  ToolGroupMemberEntry.fromJson(
                    Map<String, dynamic>.from(tool),
                  ),
            ]
          : const [],
    );
  }

  ToolGroupConnectorEntry copyWith({
    bool? globalEnabled,
    bool? workspaceEnabled,
    List<ToolGroupMemberEntry>? tools,
  }) {
    final nextGlobal = globalEnabled ?? this.globalEnabled;
    final nextWorkspace = workspaceEnabled ?? this.workspaceEnabled;
    return ToolGroupConnectorEntry(
      id: id,
      name: name,
      enabled: nextGlobal && nextWorkspace,
      globalEnabled: nextGlobal,
      workspaceEnabled: nextWorkspace,
      locked: locked,
      ownerEnabled: ownerEnabled,
      tools: tools ?? this.tools,
      toolsKnown: toolsKnown,
    );
  }

  /// The same entry with one tool's switch projected optimistically.
  ToolGroupConnectorEntry withToolEnabled(String toolId, bool enabled) =>
      copyWith(
        tools: [
          for (final tool in tools)
            if (tool.id == toolId)
              ToolGroupMemberEntry(
                id: tool.id,
                kind: tool.kind,
                enabled: enabled,
                globalEnabled: tool.globalEnabled,
                workspaceEnabled: tool.workspaceEnabled,
                locked: tool.locked,
                editable: tool.editable,
              )
            else
              tool,
        ],
      );
}

/// One installed skill and its two scope answers.
class ToolGroupSkillEntry {
  const ToolGroupSkillEntry({
    required this.id,
    required this.enabled,
    required this.globalEnabled,
    required this.workspaceEnabled,
    required this.locked,
  });

  final String id;
  final bool enabled;
  final bool globalEnabled;
  final bool workspaceEnabled;
  final bool locked;

  factory ToolGroupSkillEntry.fromJson(Map<String, dynamic> json) =>
      ToolGroupSkillEntry(
        id: json['id']?.toString() ?? '',
        enabled: json['enabled'] == true,
        globalEnabled: json['global_enabled'] == true,
        workspaceEnabled: json['workspace_enabled'] != false,
        locked: json['locked'] == true,
      );
}

/// The daemon's answer for one scope's tool controls.
class ToolGroupSnapshot {
  const ToolGroupSnapshot({
    required this.groups,
    required this.workspaceId,
    required this.canWrite,
    required this.failClosed,
    required this.unresolvedGroupIds,
    this.scope = ToolControlScope.workspace,
    this.globalFailClosed = false,
    this.connectors = const [],
    this.skills = const [],
  });

  const ToolGroupSnapshot.unknown()
    : groups = const [],
      workspaceId = null,
      canWrite = false,
      failClosed = false,
      unresolvedGroupIds = const {},
      scope = ToolControlScope.workspace,
      globalFailClosed = false,
      connectors = const [],
      skills = const [];

  final List<ToolGroupEntry> groups;

  /// The workspace whose stored set this is, or null when none was resolved.
  final String? workspaceId;

  /// Whether the inspected Agent accepts a write from this caller.
  final bool canWrite;

  /// True when the inspected scope's document came from a build this Agent
  /// cannot read. Every control then reports off, and this flag explains why.
  final bool failClosed;

  /// True when the agent-level baseline is unreadable.
  final bool globalFailClosed;

  final Set<String> unresolvedGroupIds;
  final ToolControlScope scope;
  final List<ToolGroupConnectorEntry> connectors;
  final List<ToolGroupSkillEntry> skills;

  bool get isWorkspaceScope => scope == ToolControlScope.workspace;

  ToolGroupEntry? entryFor(String id) {
    for (final group in groups) {
      if (group.id == id) return group;
    }
    return null;
  }

  ToolGroupConnectorEntry? connectorFor(String name) {
    for (final connector in connectors) {
      if (connector.name == name) return connector;
    }
    return null;
  }

  ToolGroupSkillEntry? skillFor(String name) {
    for (final skill in skills) {
      if (skill.id == name) return skill;
    }
    return null;
  }

  factory ToolGroupSnapshot.fromJson(Map<String, dynamic> json) {
    final rawGroups = json['groups'];
    final groups = <ToolGroupEntry>[];
    if (rawGroups is List) {
      for (final entry in rawGroups) {
        if (entry is! Map) continue;
        final group = ToolGroupEntry.fromJson(
          Map<String, dynamic>.from(entry),
        );
        if (group.id.isEmpty) continue;
        groups.add(group);
      }
    }
    final rawConnectors = json['connectors'];
    final connectors = <ToolGroupConnectorEntry>[
      if (rawConnectors is List)
        for (final entry in rawConnectors)
          if (entry is Map)
            ToolGroupConnectorEntry.fromJson(
              Map<String, dynamic>.from(entry),
            ),
    ];
    final rawSkills = json['skills'];
    final unresolved = json['unresolved_groups'];
    return ToolGroupSnapshot(
      groups: groups,
      connectors: connectors,
      skills: <ToolGroupSkillEntry>[
        if (rawSkills is List)
          for (final entry in rawSkills)
            if (entry is Map)
              ToolGroupSkillEntry.fromJson(Map<String, dynamic>.from(entry)),
      ],
      workspaceId: json['workspace_id']?.toString(),
      scope: ToolControlScope.fromWire(json['scope']),
      canWrite: json['can_write'] == true,
      failClosed: json['fail_closed'] == true,
      globalFailClosed: json['global_fail_closed'] == true,
      unresolvedGroupIds: unresolved is List
          ? unresolved.map((value) => value.toString()).toSet()
          : const {},
    );
  }

  /// The same snapshot with one group projected optimistically.
  ToolGroupSnapshot withGroupEnabled(String id, bool enabled) =>
      ToolGroupSnapshot(
        groups: [
          for (final group in groups)
            if (group.id == id) group.copyWith(enabled: enabled) else group,
        ],
        connectors: connectors,
        skills: skills,
        workspaceId: workspaceId,
        scope: scope,
        canWrite: canWrite,
        failClosed: failClosed,
        globalFailClosed: globalFailClosed,
        unresolvedGroupIds: unresolvedGroupIds,
      );

  /// The same snapshot with one connector projected optimistically.
  ///
  /// [scope] decides which switch moved: a global write changes the baseline,
  /// a workspace write changes the narrowing. The effective value is always
  /// their conjunction, exactly as the Agent projects it.
  ToolGroupSnapshot withConnectorEnabled(
    String name,
    bool enabled, {
    required ToolControlScope scope,
  }) => ToolGroupSnapshot(
    groups: groups,
    connectors: [
      for (final connector in connectors)
        if (connector.name == name)
          connector.copyWith(
            globalEnabled: scope == ToolControlScope.global ? enabled : null,
            workspaceEnabled: scope == ToolControlScope.workspace
                ? enabled
                : null,
          )
        else
          connector,
    ],
    skills: skills,
    workspaceId: workspaceId,
    scope: scope,
    canWrite: canWrite,
    failClosed: failClosed,
    globalFailClosed: globalFailClosed,
    unresolvedGroupIds: unresolvedGroupIds,
  );

  /// The same snapshot with one connector tool projected optimistically.
  ToolGroupSnapshot withConnectorToolEnabled(
    String connector,
    String toolId,
    bool enabled,
  ) => ToolGroupSnapshot(
    groups: groups,
    connectors: [
      for (final entry in connectors)
        if (entry.name == connector)
          entry.withToolEnabled(toolId, enabled)
        else
          entry,
    ],
    skills: skills,
    workspaceId: workspaceId,
    scope: scope,
    canWrite: canWrite,
    failClosed: failClosed,
    globalFailClosed: globalFailClosed,
    unresolvedGroupIds: unresolvedGroupIds,
  );

  /// The same snapshot with one skill key projected optimistically.
  ToolGroupSnapshot withSkillEnabled(String name, bool enabled) =>
      ToolGroupSnapshot(
        groups: groups,
        connectors: connectors,
        skills: [
          for (final skill in skills)
            if (skill.id == name)
              ToolGroupSkillEntry(
                id: skill.id,
                enabled: enabled,
                globalEnabled: skill.globalEnabled,
                workspaceEnabled: enabled,
                locked: skill.locked,
              )
            else
              skill,
        ],
        workspaceId: workspaceId,
        scope: scope,
        canWrite: canWrite,
        failClosed: failClosed,
        globalFailClosed: globalFailClosed,
        unresolvedGroupIds: unresolvedGroupIds,
      );
}

/// The Client transport for the tool-control protocol.
///
/// Reads and writes go through [DeviceCommandClient] with an explicit device, so
/// a local and a cloud route are identical and the page selects no transport.
class ToolGroupsClient {
  ToolGroupsClient({
    DeviceCommandClient? commandClient,
    DeviceConnectionCoordinator? connectionCoordinator,
  }) : assert(commandClient != null || connectionCoordinator != null),
       _commands =
           commandClient ??
           DeviceCommandClient(connectionCoordinator: connectionCoordinator!);

  final DeviceCommandClient _commands;

  Future<ToolGroupSnapshot> list(
    DeviceConfig device, {
    String? workspaceId,
    ToolControlScope scope = ToolControlScope.workspace,
  }) async {
    final payload = await _commands.request(
      device: device,
      command: 'tools.groups',
      expectedEvent: 'tools_groups_result',
      payload: {
        'scope': scope.name,
        if (workspaceId != null && workspaceId.trim().isNotEmpty)
          'workspace_id': workspaceId.trim(),
      },
    );
    return ToolGroupSnapshot.fromJson(payload);
  }

  /// Switches one control and returns the Agent's authoritative projection.
  ///
  /// Exactly one of [toolId], [skillId], or [connectorId] may be set; without
  /// one the write changes the group itself. A workspace write can only turn
  /// something off (or back on after its own local disable): the Agent refuses
  /// a local enable while the global baseline is off.
  Future<ToolGroupSnapshot> setGroup(
    DeviceConfig device, {
    required String groupId,
    required bool enabled,
    String? workspaceId,
    ToolControlScope scope = ToolControlScope.workspace,
    String? toolId,
    String? skillId,
    String? connectorId,
  }) async {
    final payload = await _commands.request(
      device: device,
      command: 'tools.set_group',
      expectedEvent: 'tools_set_group_result',
      payload: {
        'group_id': groupId,
        'enabled': enabled,
        'scope': scope.name,
        if (workspaceId != null && workspaceId.trim().isNotEmpty)
          'workspace_id': workspaceId.trim(),
        if (toolId != null && toolId.trim().isNotEmpty) 'tool_id': toolId.trim(),
        if (skillId != null && skillId.trim().isNotEmpty)
          'skill_id': skillId.trim(),
        if (connectorId != null && connectorId.trim().isNotEmpty)
          'connector_id': connectorId.trim(),
      },
    );
    return ToolGroupSnapshot.fromJson(payload);
  }
}
