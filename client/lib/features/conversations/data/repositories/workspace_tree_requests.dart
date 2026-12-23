import 'dart:async';

import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/repositories/conversation_repository.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';

/// Deduplicates in-flight `browseWorkspaceTree` requests by `(device, workspace, path)`.
class WorkspaceTreeRequests {
  WorkspaceTreeRequests(this._transport);

  final ConversationRepository _transport;
  final Map<(String, String, String), Future<WorkspaceTreeSnapshot>> _inFlight = {};

  Future<WorkspaceTreeSnapshot> browse(
    DeviceConfig device, {
    String? workspaceId,
    String? path,
  }) {
    final normalizedWorkspaceId = workspaceId?.trim() ?? '';
    final normalizedPath = path?.trim() ?? '';
    final key = (device.id, normalizedWorkspaceId, normalizedPath);
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _transport.browseWorkspaceTree(
      device,
      workspaceId: normalizedWorkspaceId.isEmpty ? null : normalizedWorkspaceId,
      path: normalizedPath.isEmpty ? null : normalizedPath,
    );
    _inFlight[key] = future;
    return future.whenComplete(() {
      if (identical(_inFlight[key], future)) unawaited(_inFlight.remove(key));
    });
  }

  void clearDevice(String deviceId) => _inFlight.removeWhere((key, _) => key.$1 == deviceId);
}
