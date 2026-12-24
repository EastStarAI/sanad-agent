import 'package:path/path.dart' as p;
import 'package:sanad_agent/core/di.dart';
import 'package:sanad_agent/evolution/models/session_workspace_scope.dart';
import 'package:sanad_agent/evolution/session_manager.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';

import 'workspace_path_resolver.dart';

/// Resolves the execution target shared by a turn's tools, workspace context,
/// project instructions, and skills.
class ExecutionTargetResolver {
  const ExecutionTargetResolver({
    required LocalWorkspaceRuntimeService workspaceRuntimeService,
    WorkspacePathResolver pathResolver = const WorkspacePathResolver(),
  }) : _workspaceRuntimeService = workspaceRuntimeService,
       _pathResolver = pathResolver;

  final LocalWorkspaceRuntimeService _workspaceRuntimeService;
  final WorkspacePathResolver _pathResolver;

  Future<({String path, String? name})?> resolve(
    AgentTurnRequest request,
  ) async {
    final execRoot = request.executionRoot;
    if (execRoot != null && execRoot.isNotEmpty) {
      return _executionRootTarget(execRoot);
    }

    final effectiveId = request.effectiveWorkspaceId;
    final execRootPath = executionRootOfWorkspaceId(effectiveId);
    if (execRootPath != null) {
      return _executionRootTarget(execRootPath);
    }

    if (effectiveId != null && effectiveId.isNotEmpty) {
      final workspace = await _workspaceRuntimeService.describeWorkspace(
        effectiveId,
      );
      final workspacePath = workspace?['path'] as String?;
      if (workspacePath != null && workspacePath.isNotEmpty) {
        return (path: workspacePath, name: workspace?['name'] as String?);
      }
    }

    if (getIt.isRegistered<SessionManager>()) {
      final sessionMeta = getIt<SessionManager>().getSessionMetadata(
        request.sessionId,
      );
      final sessionExecRoot = sessionMeta?['execution_root']?.toString();
      if (sessionExecRoot != null && sessionExecRoot.isNotEmpty) {
        return _executionRootTarget(sessionExecRoot);
      }
      final sessionWorkspacePath = sessionMeta?['workspace_path']?.toString();
      if (sessionWorkspacePath != null && sessionWorkspacePath.isNotEmpty) {
        return (path: sessionWorkspacePath, name: null);
      }
    }
    return null;
  }

  ({String path, String? name})? _executionRootTarget(String root) {
    final path = _pathResolver.validateAndNormalizeExecutionRoot(root);
    if (path == null) return null;
    return (path: path, name: p.basename(path));
  }
}
