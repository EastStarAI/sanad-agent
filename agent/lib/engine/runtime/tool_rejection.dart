import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';

/// The typed result of a tool call that cannot run.
///
/// Two cases reach this owner: a name the registry does not know, and a tool
/// the turn refuses for policy (a group switched off, a connector tool narrowed
/// off, or a registered connector tool no longer offered). The second is a
/// policy rejection, so it is reported as `permission_denied` with the named
/// reason instead of a generic failure — the call is refused, not attempted.
class ToolRejection {
  const ToolRejection._();

  static ToolExecutionResult forCall(ToolsRegistry registry, String name) {
    final refusalReason = registry.refusalReason(name);
    if (refusalReason == null) {
      return ToolExecutionResult.text(
        'Error: Tool $name not found',
        isError: true,
        errorCode: ToolResultErrorCode.notFound,
      );
    }
    return ToolExecutionResult.text(
      'Error: $refusalReason',
      isError: true,
      errorCode: ToolResultErrorCode.permissionDenied,
    );
  }
}
