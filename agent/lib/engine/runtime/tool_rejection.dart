import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';

/// The typed result of a tool call that cannot run.
///
/// Two cases reach this owner: a name the registry does not offer, and a tool
/// whose group is switched off for the workspace. The second is a policy
/// rejection, so it is reported as `permission_denied` with the group that
/// removed the tool instead of a generic failure — the call is refused, not
/// attempted.
class ToolRejection {
  const ToolRejection._();

  static ToolExecutionResult forCall(ToolsRegistry registry, String name) {
    final blockedReason = registry.blockedReason(name);
    if (blockedReason == null) {
      return ToolExecutionResult.text(
        'Error: Tool $name not found',
        isError: true,
        errorCode: ToolResultErrorCode.notFound,
      );
    }
    return ToolExecutionResult.text(
      'Error: $blockedReason',
      isError: true,
      errorCode: ToolResultErrorCode.permissionDenied,
    );
  }
}
