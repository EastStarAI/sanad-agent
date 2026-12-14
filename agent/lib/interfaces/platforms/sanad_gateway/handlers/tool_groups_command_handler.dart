import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/registry/tool_group_store.dart';
import 'package:sanad_agent/capabilities/registry/tool_groups.dart';
import 'package:sanad_agent/interfaces/platforms/sanad_gateway/protocol/canonical_events.dart';
import 'package:sanad_agent/interfaces/runtime/local_workspace_runtime_service.dart';

import 'support/agent_event_envelope.dart';

/// Handles the workspace tool-group surface: the groups and their tool counts,
/// and the single-group write the Tools tab sends.
///
/// Group membership is derived here from the declared tool category, so the
/// Client never maintains a second list of tools. The disabled set belongs to
/// one workspace, and a write is refused for a caller that is not a device
/// owner, for a group the daemon does not classify, and for a stored document
/// this build cannot read.
class ToolGroupsCommandHandler {
  ToolGroupsCommandHandler({
    required LocalWorkspaceRuntimeService runtimeService,
    ToolGroupStore? store,
  }) : _runtimeService = runtimeService,
       _store = store ?? ToolGroupStore();

  final LocalWorkspaceRuntimeService _runtimeService;
  final ToolGroupStore _store;

  Future<Map<String, dynamic>> buildGroupsEnvelope(CanonicalEvent event) async {
    final requestId = event.payload['request_id'] as String?;
    final authority = _authority(event);
    final workspace = await _resolveWorkspace(event.payload);
    final policy = workspace.path == null
        ? ToolGroupPolicy.empty
        : await _store.read(workspace.path);
    return buildAgentEventEnvelope(
      CanonicalEvent(
        type: CanonicalEventTypes.toolsGroupsResult,
        payload: {
          'request_id': requestId,
          ..._project(policy, workspace, canWrite: _canWrite(authority, workspace, policy)),
        },
      ),
    );
  }

  Future<Map<String, dynamic>> buildSetGroupEnvelope(
    CanonicalEvent event,
  ) async {
    final requestId = event.payload['request_id'] as String?;
    final authority = _authority(event);
    final rawGroupId = event.payload['group_id'];
    final groupId = rawGroupId is String ? rawGroupId.trim() : '';
    final enabled = event.payload['enabled'];
    if (groupId.isEmpty || enabled is! bool) {
      return _error(
        requestId,
        'invalid_request',
        'group_id and a boolean enabled value are required.',
      );
    }
    if (!authority.isOwner) {
      return _error(
        requestId,
        'forbidden',
        'Changing tool groups requires a device owner turn.',
      );
    }
    final workspace = await _resolveWorkspace(event.payload);
    final path = workspace.path;
    if (path == null) {
      return _error(
        requestId,
        'workspace_required',
        'Tool groups are stored per workspace, so a workspace is required.',
      );
    }
    try {
      final policy = await _store.setGroup(
        path,
        groupId: groupId,
        enabled: enabled,
      );
      return buildAgentEventEnvelope(
        CanonicalEvent(
          type: CanonicalEventTypes.toolsSetGroupResult,
          payload: {
            'request_id': requestId,
            'group_id': groupId,
            'enabled': enabled,
            ..._project(policy, workspace, canWrite: true),
          },
        ),
      );
    } on UnknownToolGroupException {
      return _error(
        requestId,
        'unsupported_group',
        'This Agent does not classify that tool group.',
      );
    } on ToolGroupDocumentException {
      return _error(
        requestId,
        'unsupported_document',
        'The stored tool group settings were written by a newer Agent.',
      );
    } catch (_) {
      return _error(
        requestId,
        'write_failed',
        'The tool group setting could not be saved.',
      );
    }
  }

  /// The readable projection of one workspace's policy.
  ///
  /// Member counts come from the declared core inventory, which the daemon
  /// keeps current for tools a turn has not assembled yet; enforcement itself
  /// always classifies the live tool specification.
  Map<String, dynamic> _project(
    ToolGroupPolicy policy,
    _WorkspaceTarget workspace, {
    required bool canWrite,
  }) => {
    'workspace_id': workspace.id,
    'version': ToolGroupPolicy.schemaVersion,
    'fail_closed': policy.failClosed,
    'unresolved_groups': (policy.unresolvedGroupIds.toList()..sort()),
    'can_write': canWrite,
    'groups': [
      for (final id in ToolGroups.coreGroupIds)
        {
          'id': id,
          'kind': 'core',
          'tool_count': ToolGroups.declaredToolCount(id),
          'enabled': policy.isGroupEnabled(id),
        },
    ],
  };

  bool _canWrite(
    CommandAuthority authority,
    _WorkspaceTarget workspace,
    ToolGroupPolicy policy,
  ) => authority.isOwner && workspace.path != null && !policy.failClosed;

  CommandAuthority _authority(CanonicalEvent event) =>
      CommandAuthority.fromStamped(event.payload[CommandAuthority.payloadKey]);

  /// Resolves the workspace of a request: an explicit id first, then a supplied
  /// path. Reading never registers a workspace.
  Future<_WorkspaceTarget> _resolveWorkspace(Map<String, dynamic> payload) async {
    final id = (payload['workspace_id'] as String?)?.trim() ?? '';
    if (id.isNotEmpty) {
      final byId = await _runtimeService.describeWorkspaceById(id);
      final path = byId?['path']?.toString().trim() ?? '';
      return _WorkspaceTarget(id: id, path: path.isEmpty ? null : path);
    }
    final suppliedPath = (payload['workspace_path'] as String?)?.trim() ?? '';
    if (suppliedPath.isEmpty) return const _WorkspaceTarget(id: '', path: null);
    final byPath = await _runtimeService.describeWorkspace(suppliedPath);
    final resolvedId = byPath?['id']?.toString().trim() ?? '';
    return _WorkspaceTarget(
      id: resolvedId.isEmpty ? suppliedPath : resolvedId,
      path: suppliedPath,
    );
  }

  Map<String, dynamic> _error(
    String? requestId,
    String code,
    String message,
  ) => buildAgentEventEnvelope(
    CanonicalEvent(
      type: 'error',
      payload: {
        'request_id': requestId,
        'code': code,
        'message': message,
      },
    ),
  );
}

/// The workspace a tool-group request names, and the folder its settings live
/// beside.
class _WorkspaceTarget {
  const _WorkspaceTarget({required this.id, required this.path});

  final String id;
  final String? path;
}
