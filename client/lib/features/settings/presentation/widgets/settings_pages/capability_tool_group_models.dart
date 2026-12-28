import 'package:flutter/material.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Who contributes a tool row.
enum CapabilityToolRowKind { connector, agent }

/// One row of the Tools tab, unifying an agent-owned group and a connector.
@immutable
class CapabilityToolRow {
  const CapabilityToolRow({
    required this.id,
    required this.daemonId,
    required this.label,
    required this.description,
    required this.kind,
    required this.enabled,
    required this.globalEnabled,
    required this.workspaceEnabled,
    required this.locked,
    required this.canWrite,
    this.controlKind = ToolGroupControlKind.perTool,
    this.toolCount,
    this.members = const [],
    this.copyKey,
    this.ownerEnabled = true,
    this.toolsKnown = true,
  });

  /// Surface identity used by widget keys: `core:<id>` or `connector:<name>`.
  final String id;

  /// The Agent id behind [id]: a group id or a connector name.
  final String daemonId;

  final String label;
  final String description;
  final CapabilityToolRowKind kind;
  final bool enabled;
  final bool globalEnabled;
  final bool workspaceEnabled;
  final bool locked;
  final bool canWrite;
  final ToolGroupControlKind controlKind;
  final int? toolCount;
  final List<ToolGroupMemberEntry> members;
  final String? copyKey;
  final bool ownerEnabled;

  /// Whether [members] is the complete list the source exposes.
  ///
  /// A connector that was never inspected in this workspace reports only the
  /// tools it already knows about, so its detail says so instead of claiming a
  /// complete inventory.
  final bool toolsKnown;

  bool get isConnector => kind == CapabilityToolRowKind.connector;
  bool get isAllTogether => controlKind == ToolGroupControlKind.allTogether;

  /// Builds the row of one agent-owned group.
  factory CapabilityToolRow.fromGroup(
    ToolGroupEntry group, {
    required AppLocalizations l10n,
    required bool canWrite,
    required bool workspaceScope,
  }) => CapabilityToolRow(
    id: 'core:${group.id}',
    daemonId: group.id,
    label: toolGroupTitle(l10n, group.copyKey, group.title),
    description: toolGroupDescription(l10n, group.copyKey, group.description),
    kind: CapabilityToolRowKind.agent,
    controlKind: group.kind,
    enabled: group.enabled,
    globalEnabled: group.globalEnabled,
    workspaceEnabled: group.workspaceEnabled,
    locked: workspaceScope && group.locked,
    canWrite: canWrite,
    toolCount: group.toolCount,
    members: group.tools,
    copyKey: group.copyKey,
  );

  /// Builds the row of one connector, merging the connector inventory with the
  /// narrowing the tool-control projection reports for it.
  factory CapabilityToolRow.fromConnector({
    required String name,
    required bool ownerEnabled,
    ToolGroupConnectorEntry? control,
    required bool canWrite,
    required bool workspaceScope,
  }) => CapabilityToolRow(
    id: 'connector:$name',
    daemonId: name,
    label: name,
    description: '',
    kind: CapabilityToolRowKind.connector,
    enabled: control?.enabled ?? ownerEnabled,
    globalEnabled: control?.globalEnabled ?? ownerEnabled,
    workspaceEnabled: control?.workspaceEnabled ?? true,
    locked: workspaceScope && (control?.locked ?? !ownerEnabled),
    canWrite: canWrite,
    ownerEnabled: ownerEnabled,
    toolCount: control?.tools.length,
    members: control?.tools ?? const [],
    toolsKnown: control?.toolsKnown ?? false,
  );
}

/// The localized title of a group, falling back to the Agent's English text for
/// a key this Client does not know yet.
String toolGroupTitle(
  AppLocalizations l10n,
  String? copyKey,
  String? fallback,
) => switch (copyKey) {
  'tool_group.files' => l10n.capabilitiesCoreGroupFiles,
  'tool_group.shell' => l10n.capabilitiesCoreGroupShell,
  'tool_group.web_search' => l10n.capabilitiesCoreGroupWebSearch,
  'tool_group.computer_use' => l10n.capabilitiesCoreGroupComputerUse,
  'tool_group.planning_memory' => l10n.capabilitiesGroupPlanningMemory,
  'tool_group.background_tasks' => l10n.capabilitiesGroupBackgroundTasks,
  'tool_group.skills' => l10n.capabilitiesGroupSkills,
  'tool_group.interaction_secrets' => l10n.capabilitiesGroupInteractionSecrets,
  'tool_group.host_platform' => l10n.capabilitiesGroupHostPlatform,
  'tool_group.discovery' => l10n.capabilitiesGroupDiscovery,
  'tool_group.other' => l10n.capabilitiesGroupOther,
  _ => fallback ?? copyKey ?? '',
};

/// The localized description of a group, with the Agent's English text as the
/// fallback for an unknown key.
String toolGroupDescription(
  AppLocalizations l10n,
  String? copyKey,
  String? fallback,
) => switch (copyKey) {
  'tool_group.files' => l10n.capabilitiesGroupFilesDescription,
  'tool_group.shell' => l10n.capabilitiesGroupShellDescription,
  'tool_group.web_search' => l10n.capabilitiesGroupWebSearchDescription,
  'tool_group.computer_use' => l10n.capabilitiesGroupComputerUseDescription,
  'tool_group.planning_memory' => l10n.capabilitiesGroupPlanningMemoryDescription,
  'tool_group.background_tasks' =>
    l10n.capabilitiesGroupBackgroundTasksDescription,
  'tool_group.skills' => l10n.capabilitiesGroupSkillsDescription,
  'tool_group.interaction_secrets' =>
    l10n.capabilitiesGroupInteractionSecretsDescription,
  'tool_group.host_platform' => l10n.capabilitiesGroupHostPlatformDescription,
  'tool_group.discovery' => l10n.capabilitiesGroupDiscoveryDescription,
  'tool_group.other' => l10n.capabilitiesGroupOtherDescription,
  _ => fallback ?? '',
};

/// The icon of a group row. A connector keeps the extension icon.
IconData toolGroupIcon(String daemonId, {bool connector = false}) {
  if (connector) return Icons.extension_outlined;
  return switch (daemonId) {
    'files' => Icons.folder_outlined,
    'shell' => Icons.terminal_outlined,
    'web_search' => Icons.travel_explore_outlined,
    'computer_use' => Icons.desktop_windows_outlined,
    'planning_memory' => Icons.psychology_outlined,
    'background_tasks' => Icons.layers_outlined,
    'skills' => Icons.auto_awesome_outlined,
    'interaction_secrets' => Icons.forum_outlined,
    'host_platform' => Icons.devices_other_outlined,
    'discovery' => Icons.manage_search_outlined,
    _ => Icons.widgets_outlined,
  };
}
