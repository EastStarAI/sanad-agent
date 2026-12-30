import 'package:sanad_agent/evolution/models/session_state.dart';
import 'package:sanad_agent/evolution/models/session_workspace_scope.dart';

import 'wire_instant.dart';

/// Builds the canonical projection of one session.
///
/// [sessionMetadata] is the session's durable metadata, read at projection time.
/// Every projection states the permission pair the Agent actually enforces —
/// `metadata.allow_all_tools` (bool) and `metadata.permission_mode` — so a
/// client never has to infer a mode from a partial map, and a payload can never
/// describe an older authority than the stored one.
Map<String, dynamic> buildSessionPayload({
  required SessionState session,
  Map<String, dynamic>? sessionMetadata,
  Map<String, dynamic>? metadataOverrides,
  Map<String, dynamic>? thinkingControl,
  Map<String, dynamic>? thinkingCorrection,
}) {
  final persistedMetadata = sessionMetadata == null
      ? <String, dynamic>{}
      : Map<String, dynamic>.from(sessionMetadata);
  final mergedMetadata = {...persistedMetadata, ...?metadataOverrides}
    // Command text is executable authority: never project it (Task 720).
    ..remove('conversation_hooks')
    ..remove('conversation_hooks_admitted_v1');
  if (persistedMetadata.containsKey('allow_all_tools')) {
    final allowAllTools =
        persistedMetadata['allow_all_tools'] == true ||
        persistedMetadata['allow_all_tools'] == 'true';
    mergedMetadata['allow_all_tools'] = allowAllTools;
    mergedMetadata['permission_mode'] = allowAllTools
        ? 'full_access'
        : 'default_mode';
  } else if (mergedMetadata['allow_all_tools'] == true) {
    mergedMetadata['permission_mode'] ??= 'full_access';
  } else if (mergedMetadata['permission_mode'] == 'full_access') {
    mergedMetadata['permission_mode'] = 'default_mode';
  }
  final workspace = persistedMetadata['workspace'];
  final workspaceMap = workspace is Map
      ? Map<String, dynamic>.from(workspace)
      : null;
  final executionRoot = persistedMetadata['execution_root']?.toString().trim();
  final workspaceId = session.workspaceId?.trim().isNotEmpty == true
      ? session.workspaceId!.trim()
      : (persistedMetadata['workspace_id']?.toString() ??
            (executionRoot?.isNotEmpty == true
                ? execRootWorkspaceId(executionRoot!)
                : null));
  final workspaceName =
      workspaceMap?['name']?.toString() ??
      persistedMetadata['workspace_name']?.toString() ??
      (executionRoot?.isNotEmpty == true
          ? (executionRoot!
                    .split(RegExp(r'[/\\]'))
                    .where((s) => s.isNotEmpty)
                    .lastOrNull ??
                'Workspace')
          : null);
  final workspacePath =
      workspaceMap?['path']?.toString() ??
      persistedMetadata['workspace_path']?.toString() ??
      (executionRoot?.isNotEmpty == true ? executionRoot : null);
  final workspaceTrustState =
      workspaceMap?['trust_state']?.toString() ??
      persistedMetadata['workspace_trust_state']?.toString() ??
      (executionRoot?.isNotEmpty == true ? 'untrusted' : null);

  final provider = session.providerId?.trim().isNotEmpty == true
      ? session.providerId!.trim()
      : persistedMetadata['provider']?.toString();
  final thinkingMode = session.thinkingMode?.trim().isNotEmpty == true
      ? session.thinkingMode!.trim()
      : persistedMetadata['thinking_mode']?.toString();

  return {
    'id': session.sessionId,
    'session_id': session.sessionId,
    'title': session.title ?? 'Untitled Session',
    'created_at': WireInstant.encode(session.createdAt),
    'updated_at': WireInstant.encode(session.updatedAt),
    'last_user_message_at': WireInstant.encode(
      session.lastUserMessageAt ?? session.createdAt,
    ),
    'model': session.model,
    if (persistedMetadata['model_display'] != null)
      'model_display': persistedMetadata['model_display'],
    if (provider != null && provider.isNotEmpty) ...{
      'provider_instance_id': provider,
      'model_provider': provider,
      'route_revision': session.routeRevision,
      'route_updated_at': WireInstant.encode(session.routeUpdatedAt),
    },
    'history_revision': session.historyRevision,
    'lineage_id': session.lineageId,
    'fork_sequence': session.forkSequence,
    if (session.parentSessionId != null)
      'parent_session_id': session.parentSessionId,
    if (session.forkedFromMessageId != null)
      'forked_from_message_id': session.forkedFromMessageId,
    if (session.forkedFromTurnId != null)
      'forked_from_turn_id': session.forkedFromTurnId,
    if (thinkingMode != null && thinkingMode.isNotEmpty)
      'thinking_mode': thinkingMode,
    'thinking_control': ?thinkingControl,
    'thinking_correction': ?thinkingCorrection,
    if (mergedMetadata['context_tokens'] != null)
      'context_tokens': mergedMetadata['context_tokens'],
    if (mergedMetadata['context_usage'] is Map)
      'context_usage': mergedMetadata['context_usage'],
    if (workspaceId != null && workspaceId.isNotEmpty)
      'workspace_id': workspaceId,
    if (workspaceName != null && workspaceName.isNotEmpty)
      'workspace_name': workspaceName,
    if (workspacePath != null && workspacePath.isNotEmpty)
      'workspace_path': workspacePath,
    if (workspaceTrustState != null && workspaceTrustState.isNotEmpty)
      'workspace_trust_state': workspaceTrustState,
    // The permission mode a session owns is projected beside its workspace so a
    // client can read both from one place, even when it ignores `metadata`.
    if (mergedMetadata['permission_mode'] != null)
      'permission_mode': mergedMetadata['permission_mode'],
    if (mergedMetadata.isNotEmpty) 'metadata': mergedMetadata,
  };
}
