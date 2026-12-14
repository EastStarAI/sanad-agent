import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/data/device_connection_coordinator.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// One daemon-derived core tool group and its state in one workspace.
class ToolGroupEntry {
  const ToolGroupEntry({
    required this.id,
    required this.toolCount,
    required this.enabled,
  });

  /// Locale-independent identity, never derived from a translated label.
  final String id;

  /// How many tools the daemon declares for this group.
  final int toolCount;
  final bool enabled;

  factory ToolGroupEntry.fromJson(Map<String, dynamic> json) => ToolGroupEntry(
    id: json['id']?.toString() ?? '',
    toolCount: json['tool_count'] is int ? json['tool_count'] as int : 0,
    enabled: json['enabled'] == true,
  );
}

/// The daemon's answer for one workspace's tool groups.
class ToolGroupSnapshot {
  const ToolGroupSnapshot({
    required this.groups,
    required this.workspaceId,
    required this.canWrite,
    required this.failClosed,
    required this.unresolvedGroupIds,
  });

  const ToolGroupSnapshot.unknown()
    : groups = const [],
      workspaceId = null,
      canWrite = false,
      failClosed = false,
      unresolvedGroupIds = const {};

  final List<ToolGroupEntry> groups;

  /// The workspace whose stored set this is, or null when none was resolved.
  final String? workspaceId;

  /// Whether the inspected Agent accepts a write from this caller.
  final bool canWrite;

  /// True when the stored document came from a build this Agent cannot read.
  /// Every group then reports `enabled: false`, which this flag explains.
  final bool failClosed;

  /// Stored group ids this Agent does not classify.
  final Set<String> unresolvedGroupIds;

  ToolGroupEntry? entryFor(String id) {
    for (final group in groups) {
      if (group.id == id) return group;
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
    final unresolved = json['unresolved_groups'];
    return ToolGroupSnapshot(
      groups: groups,
      workspaceId: json['workspace_id']?.toString(),
      canWrite: json['can_write'] == true,
      failClosed: json['fail_closed'] == true,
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
            if (group.id == id)
              ToolGroupEntry(
                id: group.id,
                toolCount: group.toolCount,
                enabled: enabled,
              )
            else
              group,
        ],
        workspaceId: workspaceId,
        canWrite: canWrite,
        failClosed: failClosed,
        unresolvedGroupIds: unresolvedGroupIds,
      );
}

/// The Client transport for the workspace tool-group protocol.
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
  }) async {
    final payload = await _commands.request(
      device: device,
      command: 'tools.groups',
      expectedEvent: 'tools_groups_result',
      payload: {
        if (workspaceId != null && workspaceId.trim().isNotEmpty)
          'workspace_id': workspaceId.trim(),
      },
    );
    return ToolGroupSnapshot.fromJson(payload);
  }

  /// Switches one core group and returns the Agent's authoritative projection.
  Future<ToolGroupSnapshot> setGroup(
    DeviceConfig device, {
    required String groupId,
    required bool enabled,
    String? workspaceId,
  }) async {
    final payload = await _commands.request(
      device: device,
      command: 'tools.set_group',
      expectedEvent: 'tools_set_group_result',
      payload: {
        'group_id': groupId,
        'enabled': enabled,
        if (workspaceId != null && workspaceId.trim().isNotEmpty)
          'workspace_id': workspaceId.trim(),
      },
    );
    return ToolGroupSnapshot.fromJson(payload);
  }
}
