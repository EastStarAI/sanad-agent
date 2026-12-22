import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Decides which scope a connector write belongs to on one surface.
///
/// It is the one owner of the read scope, the default write scope, the scope
/// label, and the rule that a server already configured device-wide is edited
/// there even from a workspace surface, so a toggle never copies the device
/// configuration into the workspace as an override.
class ConnectorWriteScope {
  ConnectorWriteScope({String? workspaceId, this.workspaceName})
    : workspaceId = _normalize(workspaceId);

  static String? _normalize(String? id) {
    final trimmed = id?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }

  /// The workspace this surface reads, or null for the device-wide scope.
  final String? workspaceId;

  /// The workspace name shown in the scope label, when the surface has one.
  final String? workspaceName;

  /// The scope a new server write belongs to on this surface.
  McpConfigScope get defaultWriteScope =>
      workspaceId == null ? McpConfigScope.global : McpConfigScope.workspace;

  /// The scope label shown when adding a server.
  String label(BuildContext context) => workspaceId == null
      ? AppLocalizations.of(context)!.mcpScopeDevice
      : (workspaceName ?? AppLocalizations.of(context)!.workspaceLabel);

  /// Where a write for [serverName] belongs.
  ///
  /// Everything else, including a new server, belongs to the workspace when
  /// this surface is workspace-scoped.
  ({McpConfigScope scope, String? workspaceId}) targetFor(
    String serverName,
    McpRuntimeSnapshot? snapshot,
  ) {
    final workspaceId = this.workspaceId;
    if (workspaceId == null) {
      return (scope: McpConfigScope.global, workspaceId: null);
    }
    bool hasServer(McpRuntimeSection section) =>
        section.servers.any((server) => server.name == serverName);
    if (snapshot != null &&
        !hasServer(snapshot.workspace) &&
        hasServer(snapshot.global)) {
      return (scope: McpConfigScope.global, workspaceId: null);
    }
    return (scope: McpConfigScope.workspace, workspaceId: workspaceId);
  }
}
