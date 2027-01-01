import 'package:meta/meta.dart';

import '../models/local_tool_spec.dart';

export 'tool_group_policy.dart';

/// How a group's members are controlled.
///
/// The kind is owned by the Agent and fixed for the build: the Client renders
/// the control the kind describes and never decides it.
enum ToolGroupKind {
  /// One group switch plus one editable key per member. Switching the group
  /// off leaves each member's own stored state untouched, so switching it back
  /// on restores exactly the members that were on before.
  perTool('per_tool'),

  /// One switch for the whole group. Member keys mirror it and are not
  /// separately editable.
  allTogether('all_together');

  const ToolGroupKind(this.wire);

  /// Stable, locale-independent value on the protocol.
  final String wire;

  static ToolGroupKind? fromWire(Object? value) {
    for (final kind in values) {
      if (kind.wire == value) return kind;
    }
    return null;
  }
}

/// One agent-owned tool group: a stable identity, its presentation, and the
/// classification that derives its members.
///
/// Membership is derived from the live [LocalToolSpec] of each tool, never
/// hand-maintained by the Client. [toolNames] and [categories] are the Agent's
/// own classification rules; the Client only renders what the Agent reports.
@immutable
class ToolGroupDefinition {
  const ToolGroupDefinition({
    required this.id,
    required this.copyKey,
    required this.title,
    required this.description,
    required this.kind,
    this.categories = const <String>{},
    this.toolNames = const <String>{},
  });

  /// Stable group identity used by the protocol and the stored documents.
  final String id;

  /// Stable localization key. The Client resolves it through its own catalog
  /// and falls back to [title] for a key it does not know yet.
  final String copyKey;

  /// English fallback title, always present.
  final String title;

  /// English fallback description, always present.
  final String description;

  /// Whether members are individually editable.
  final ToolGroupKind kind;

  /// Declared categories this group owns.
  final Set<String> categories;

  /// Tool names this group owns regardless of their declared category.
  ///
  /// Used for tools whose category is a broad family (`core`, `system`) but
  /// whose capability belongs to one group.
  final Set<String> toolNames;

  bool get isAllTogether => kind == ToolGroupKind.allTogether;
}

/// The complete agent-owned tool inventory, grouped.
///
/// Every built-in, platform, plugin, and discovery tool lands in exactly one
/// group (or in a connector group, which the connector owns). The `other` group
/// is the catch-all: a tool family this build cannot place is still visible and
/// controllable instead of disappearing from the surface.
class ToolGroups {
  const ToolGroups._();

  static const String files = 'files';
  static const String shell = 'shell';
  static const String webSearch = 'web_search';
  static const String computerUse = 'computer_use';
  static const String planningMemory = 'planning_memory';
  static const String backgroundTasks = 'background_tasks';
  static const String skills = 'skills';
  static const String interactionSecrets = 'interaction_secrets';
  static const String hostPlatform = 'host_platform';
  static const String discovery = 'discovery';
  static const String other = 'other';

  /// Namespace prefix that identifies a connector group.
  static const String connectorPrefix = 'connector:';

  /// Every agent-owned group, in the order the Tools tab renders them.
  static const List<ToolGroupDefinition> catalog = <ToolGroupDefinition>[
    ToolGroupDefinition(
      id: files,
      copyKey: 'tool_group.files',
      title: 'Files',
      description:
          'Read, write, edit, and search files in the workspace, and inspect '
          'images.',
      kind: ToolGroupKind.perTool,
      categories: {'workspace_io', 'workspace_search'},
      toolNames: {
        'file_read',
        'file_write',
        'file_edit',
        'view_image',
        'show_image',
        'search_glob',
        'search_grep',
      },
    ),
    ToolGroupDefinition(
      id: shell,
      copyKey: 'tool_group.shell',
      title: 'Shell',
      description: 'Run commands in the workspace shell.',
      kind: ToolGroupKind.perTool,
      categories: {'shell_execution'},
      toolNames: {'shell_execute'},
    ),
    ToolGroupDefinition(
      id: webSearch,
      copyKey: 'tool_group.web_search',
      title: 'Web search',
      description: 'Search the web and fetch pages.',
      kind: ToolGroupKind.perTool,
      categories: {'web'},
      toolNames: {'web_search', 'web_fetch'},
    ),
    ToolGroupDefinition(
      id: computerUse,
      copyKey: 'tool_group.computer_use',
      title: 'Computer use',
      description: 'See the screen and control the mouse and keyboard.',
      kind: ToolGroupKind.perTool,
      categories: {'system_control'},
      toolNames: {'system_screenshot', 'system_mouse', 'system_keyboard'},
    ),
    ToolGroupDefinition(
      id: planningMemory,
      copyKey: 'tool_group.planning_memory',
      title: 'Planning and memory',
      description: 'Persistent memory and scheduled tasks.',
      kind: ToolGroupKind.perTool,
      toolNames: {'memory', 'schedule_task'},
    ),
    ToolGroupDefinition(
      id: backgroundTasks,
      copyKey: 'tool_group.background_tasks',
      title: 'Background tasks',
      description:
          'Let the agent run tasks in the background and keep working while '
          'they finish.',
      kind: ToolGroupKind.allTogether,
      toolNames: {'background_task'},
    ),
    ToolGroupDefinition(
      id: skills,
      copyKey: 'tool_group.skills',
      title: 'Skills',
      description: 'Load an installed skill, and each skill individually.',
      kind: ToolGroupKind.perTool,
      categories: {'skills'},
      toolNames: {'skill_load'},
    ),
    ToolGroupDefinition(
      id: interactionSecrets,
      copyKey: 'tool_group.interaction_secrets',
      title: 'Interaction and secrets',
      description:
          'Ask the user a question and manage the secrets stored in the vault.',
      kind: ToolGroupKind.perTool,
      categories: {'system'},
      toolNames: {'system_ask_user', 'system_secrets'},
    ),
    ToolGroupDefinition(
      id: hostPlatform,
      copyKey: 'tool_group.host_platform',
      title: 'Host and platform',
      description:
          'Discover host capabilities and use tools the connected client '
          'provides.',
      kind: ToolGroupKind.perTool,
      categories: {'host_discovery', 'platform'},
      toolNames: {'host_capability_discovery'},
    ),
    ToolGroupDefinition(
      id: discovery,
      copyKey: 'tool_group.discovery',
      title: 'Tool discovery',
      description:
          'Search, describe, and call deferred connector and plugin tools. '
          'Switching this off withholds the discovery bridges and blocks '
          'deferred tool execution.',
      kind: ToolGroupKind.allTogether,
      categories: {'tool_discovery'},
      toolNames: {'tool_search', 'tool_describe', 'tool_call'},
    ),
    ToolGroupDefinition(
      id: other,
      copyKey: 'tool_group.other',
      title: 'Other tools',
      description:
          'Tools this Agent could not place in a named group. They stay '
          'visible and controllable here.',
      kind: ToolGroupKind.perTool,
    ),
  ];

  /// Ids of every agent-owned group, in catalog order.
  static List<String> get groupIds =>
      catalog.map((group) => group.id).toList(growable: false);

  /// The group [id] names, or `null` when this build does not classify it.
  static ToolGroupDefinition? byId(String id) {
    final trimmed = id.trim();
    for (final group in catalog) {
      if (group.id == trimmed) return group;
    }
    return null;
  }

  static bool isKnownGroup(String id) => byId(id) != null;

  /// Connector group id for [serverName].
  static String connectorGroupId(String serverName) =>
      '$connectorPrefix${serverName.trim()}';

  /// The connector namespace [spec] belongs to, or `null` for an agent tool.
  static String? connectorName(LocalToolSpec spec) {
    final name = spec.serverName?.trim() ?? '';
    if (name.isEmpty) return null;
    if (spec.source['type']?.toString() != 'mcp_server' &&
        spec.category.trim().toLowerCase() != 'mcp') {
      return null;
    }
    return name;
  }

  /// The server's own tool name for a connector [spec], or `null` for an agent
  /// tool.
  ///
  /// The stored per-tool narrowing keys the raw server name (`hello`), not the
  /// namespaced registry name (`mcp__server__hello`), because a connector's
  /// configuration and its own tool list use the raw name too. The live spec
  /// carries it as `original_name`; the namespace is only a fallback for a spec
  /// built without that metadata.
  static String? connectorToolName(LocalToolSpec spec) {
    final connector = connectorName(spec);
    if (connector == null) return null;
    final original = spec.source['original_name']?.toString().trim() ?? '';
    if (original.isNotEmpty) return original;
    final name = spec.name.trim();
    final prefix = 'mcp__${spec.serverName?.trim() ?? connector}__';
    if (name.startsWith(prefix)) return name.substring(prefix.length);
    return name;
  }

  /// Splits a namespaced connector tool name (`mcp__<server>__<tool>`) into
  /// its connector and raw tool names, or `null` when it is not one.
  ///
  /// A per-turn registry classifies a connector tool the turn withheld before
  /// it was ever registered, so this is the same mapping [connectorToolName]
  /// reads from a live spec without needing one.
  static ({String connector, String tool})? parseConnectorToolName(String name) {
    final trimmed = name.trim();
    if (!trimmed.startsWith('mcp__')) return null;
    final segments = trimmed.split('__');
    if (segments.length < 3) return null;
    final connector = segments[1].trim();
    final tool = segments.sublist(2).join('__').trim();
    if (connector.isEmpty || tool.isEmpty) return null;
    return (connector: connector, tool: tool);
  }

  /// The agent-owned group [spec] belongs to, or `null` for a connector tool.
  ///
  /// A name the Agent recognizes wins over its broad category; otherwise the
  /// declared category decides; anything left over joins [other] so no tool is
  /// ever invisible to the surface.
  static ToolGroupDefinition? groupForSpec(LocalToolSpec spec) {
    if (connectorName(spec) != null) return null;
    final name = spec.name.trim();
    for (final group in catalog) {
      if (group.toolNames.contains(name)) return group;
    }
    final category = spec.category.trim().toLowerCase();
    for (final group in catalog) {
      if (group.id == other) continue;
      if (group.categories.contains(category)) return group;
    }
    return byId(other);
  }

  /// The group id [spec] belongs to, or `null` for a connector tool.
  static String? groupIdForSpec(LocalToolSpec spec) =>
      groupForSpec(spec)?.id;

  /// The one secret tool the group lists as a member.
  static const String secretTool = 'system_secrets';

  /// Older per-tool secret names a stored settings document may hold. A
  /// document that switched off all of them keeps [secretTool] off too.
  static const List<String> legacySecretToolNames = <String>[
    'system_request_secret',
    'system_list_secrets',
    'system_delete_secret',
  ];

  /// The declared inventory, by tool name.
  ///
  /// This is the only hand-written list of built-in members, and it exists for
  /// one purpose: the size of a group before a turn has assembled its tools.
  /// Enforcement never reads it; it classifies the live [LocalToolSpec].
  static const Map<String, String> declaredTools = <String, String>{
    'file_read': 'workspace_io',
    'file_write': 'workspace_io',
    'file_edit': 'workspace_io',
    'view_image': 'workspace_io',
    'show_image': 'workspace_io',
    'search_glob': 'workspace_search',
    'search_grep': 'workspace_search',
    'shell_execute': 'shell_execution',
    'web_search': 'web',
    'web_fetch': 'web',
    'system_screenshot': 'system_control',
    'system_mouse': 'system_control',
    'system_keyboard': 'system_control',
    'memory': 'core',
    'schedule_task': 'core',
    'background_task': 'system',
    'skill_load': 'skills',
    'system_ask_user': 'system',
    secretTool: 'system',
    'host_capability_discovery': 'host_discovery',
    'tool_search': 'tool_discovery',
    'tool_describe': 'tool_discovery',
    'tool_call': 'tool_discovery',
  };

  /// One declared member's spec, for count and classification purposes.
  static LocalToolSpec declaredSpec(String name, String category) =>
      LocalToolSpec(
        name: name,
        displayName: name,
        description: 'Declared ${name.isEmpty ? 'tool' : name}.',
        inputSchema: const {'type': 'object'},
        source: const {'type': 'builtin_local', 'id': 'sanad-agent'},
        category: category,
        workspaceRequired: false,
        approval: const {'mode': 'default', 'sensitive': false},
        execution: const {'target': 'local_runtime'},
      );

  /// How many declared built-in tools belong to [groupId].
  static int declaredToolCount(String groupId) => declaredTools.entries
      .where(
        (entry) =>
            groupIdForSpec(declaredSpec(entry.key, entry.value)) == groupId,
      )
      .length;
}
