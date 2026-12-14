import 'package:equatable/equatable.dart';

import 'session.dart';

/// One conversation resolved to the device that owns it.
///
/// The sidebar "all conversations" view and the cross-device switcher render
/// the same row shape; only which metadata lines they show differs. Both read
/// this single projection so device metadata is resolved once per row instead
/// of being re-derived by each surface.
class RecentConversation extends Equatable {
  final Session session;

  /// The device that owns [session]. A session may carry a `deviceId` of its
  /// own; callers must pass the device the answer actually came from.
  final String deviceId;

  final String deviceName;

  /// Whether the owning device is reachable right now. An offline conversation
  /// stays visible from cache but cannot be opened.
  final bool deviceOnline;

  const RecentConversation({
    required this.session,
    required this.deviceId,
    required this.deviceName,
    required this.deviceOnline,
  });

  String get conversationId => session.id;

  /// Sort key: the newest user message, else the last update.
  DateTime get recency => session.lastMessageAt ?? session.updatedAt;

  /// Registered workspace name, or empty when the conversation has none.
  String get workspaceName {
    final name = session.workspaceName?.trim();
    return name == null || name.isEmpty ? '' : name;
  }

  @override
  List<Object?> get props => [session, deviceId, deviceName, deviceOnline];
}
