import '../../conversations/data/repositories/conversation_cache_repository.dart';
import '../../conversations/domain/models/workspace_file_content.dart';
import '../../conversations/domain/models/workspace_tree_snapshot.dart';
import '../../devices/domain/models/device_config.dart';
import 'local_workspace_file_reader.dart';

/// The one seam through which the Files tab reads a workspace tree and file.
///
/// The tree always comes from the Agent. One file read has two ways: directly
/// from this disk for a desktop Client whose selected Agent is on this machine
/// and whose workspace root exists here, otherwise over the connection as
/// today.
abstract interface class WorkspaceFileSource {
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig device, {
    String? workspaceId,
    String? path,
  });

  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig device,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
    String? workspaceRootPath,
  });
}

/// [WorkspaceFileSource] with the two ways: the local disk read when the
/// workspace root is known, and the conversation repository's Agent command
/// whenever the root is absent, the platform/Agent is not local, or the direct
/// read declines for any reason (containment, sensitive file, revision change,
/// failure), so the user never sees an error the Agent path would not show.
class WorkspaceFileContentSource implements WorkspaceFileSource {
  WorkspaceFileContentSource(this._repository);

  final ConversationCacheRepository _repository;

  @override
  Future<WorkspaceTreeSnapshot> browseWorkspaceTree(
    DeviceConfig device, {
    String? workspaceId,
    String? path,
  }) => _repository.browseWorkspaceTree(device, workspaceId: workspaceId, path: path);

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig device,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
    String? workspaceRootPath,
  }) async {
    final root = workspaceRootPath?.trim() ?? '';
    if (root.isNotEmpty) {
      try {
        final local = await readLocalWorkspaceFile(
          device: device,
          workspaceRootPath: root,
          relativePath: path,
          offset: offset,
          limit: limit,
          expectedRevision: expectedRevision,
        );
        if (local != null) return local;
      } catch (_) {
        // Any direct failure falls back to today's Agent path silently.
      }
    }
    return _repository.readWorkspaceFile(
      device,
      sessionId,
      workspaceId: workspaceId,
      path: path,
      offset: offset,
      limit: limit,
      expectedRevision: expectedRevision,
    );
  }
}
