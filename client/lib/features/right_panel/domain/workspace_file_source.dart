import '../../conversations/data/repositories/conversation_cache_repository.dart';
import '../../conversations/domain/models/workspace_file_content.dart';
import '../../conversations/domain/models/workspace_tree_snapshot.dart';
import '../../devices/domain/models/device_config.dart';

/// The one seam through which the Files tab reads a workspace tree and file.
///
/// Today the implementation forwards to the conversation repository's Agent
/// commands; a later task can swap in a different source without touching the
/// tree, the viewer, or their controllers.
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
  });
}

/// [WorkspaceFileSource] over the conversation cache repository's Agent
/// commands.
class RepositoryWorkspaceFileSource implements WorkspaceFileSource {
  RepositoryWorkspaceFileSource(this._repository);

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
  }) => _repository.readWorkspaceFile(
    device,
    sessionId,
    workspaceId: workspaceId,
    path: path,
    offset: offset,
    limit: limit,
    expectedRevision: expectedRevision,
  );
}
