import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';

/// The typed result of a tool call that cannot run.
///
/// Three cases reach this owner: a name the registry does not know, a tool the
/// turn refuses for policy (a group switched off, a connector tool narrowed
/// off, or a registered connector tool no longer offered), and a call whose
/// arguments could not be decoded. The policy rejection is reported as
/// `permission_denied` with the named reason instead of a generic failure, and
/// the undecodable call as `invalid_input`; in every case the call is refused,
/// not attempted.
class ToolRejection {
  const ToolRejection._();

  /// Answers a call the registry cannot execute.
  ///
  /// An undecodable call is answered first: its parse error names the tool
  /// only and never repeats the raw arguments, which can hold secrets.
  static ToolExecutionResult forCall(
    ToolsRegistry registry,
    String name, {
    String? argumentParseError,
  }) {
    if (argumentParseError != null) {
      return ToolExecutionResult.text(
        'Invalid tool arguments: $argumentParseError Tool was not executed.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
    }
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
