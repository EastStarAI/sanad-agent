import 'package:equatable/equatable.dart';

import 'package:sanad_client/features/devices/domain/models/device_config.dart';

import 'package:sanad_client/features/conversations/domain/utils/workspace_display_name.dart';

import 'session.dart';

/// One conversation resolved to the device that owns it.
///
/// The sidebar "all conversations" view and the cross-device switcher render
/// the same row shape; only which metadata lines they show differs. Both read
/// this single projection so device metadata is resolved once per row instead
/// of being re-derived by each surface.
class RecentConversation extends Equatable {
  final Session session;

  /// The device that owns [session], with the platform metadata the identity
  /// glyph needs. A session may carry a `deviceId` of its own; callers must
  /// pass the device the answer actually came from.
  ///
  /// The device is the single source of the owning device's id, name and
  /// reachability; [deviceId], [deviceName] and [deviceOnline] are its
  /// projections, never separately supplied copies.
  final DeviceConfig device;

  /// The inventory name of the owning workspace, when the caller has the
  /// device's workspace list. It outranks everything the session reports.
  final String? registeredWorkspaceName;

  const RecentConversation({
    required this.session,
    required this.device,
    this.registeredWorkspaceName,
  });

  String get deviceId => device.id;

  String get deviceName => device.name;

  /// Whether the owning device is reachable right now. An offline conversation
  /// stays visible from cache but cannot be opened.
  bool get deviceOnline => device.isOnline;

  String get conversationId => session.id;

  /// Sort key: the newest user message, else the last update.
  DateTime get recency => session.lastMessageAt ?? session.updatedAt;

  /// Registered workspace name, the reported name, or the folder name; empty
  /// when none of them is human readable. Never an identifier.
  String get workspaceName =>
      resolveWorkspaceDisplayName(
        registeredName: registeredWorkspaceName,
        name: session.workspaceName,
        path: session.workspacePath,
        workspaceId: session.workspaceId,
      ) ??
      '';

  @override
  List<Object?> get props => [session, device, registeredWorkspaceName];
}
