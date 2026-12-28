import 'package:sanad_agent/capabilities/permissions/command_authority.dart';
import 'package:sanad_agent/capabilities/permissions/permission_manager.dart';
import 'package:sanad_agent/capabilities/runtime/workspace_path_resolver.dart';
import 'package:sanad_agent/capabilities/secrets/user_secret_vault.dart';
import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/capabilities/tools/system/secret_tools.dart';
import 'package:sanad_agent/interfaces/models/agent_turn_request.dart';

import '../interactive_user_input.dart';

/// The one secret tool, offered only on a turn with daemon-stamped owner
/// authority. Every authenticated client (local or cloud) is the owner.
///
/// The owner gate stays inside this builder so the catalog cannot add the tool
/// on a turn that never proved owner authority.
List<BaseTool> buildSecretTools({
  required AgentTurnRequest request,
  required InteractiveUserInput userInput,
  required UserSecretVault? userSecrets,
  required PermissionManager permissionManager,
  String? workspacePath,
  WorkspacePathResolver pathResolver = const WorkspacePathResolver(),
}) {
  final authority = CommandAuthority.fromStamped(
    request.metadata[CommandAuthority.payloadKey],
  );
  if (!authority.isOwner) return const [];
  return [
    SystemSecretsTool(
      userInput: userInput,
      permissionManager: permissionManager,
      userSecrets: userSecrets,
      workspacePath: workspacePath,
      pathResolver: pathResolver,
    ),
  ];
}
