import 'package:sanad_agent/capabilities/registry/tools_registry.dart';
import 'package:sanad_agent/core/models/tool_call.dart';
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

  /// Answers every call whose arguments could not be decoded, before any
  /// permission request or execution, and removes it from [calls].
  ///
  /// The parse error names the tool only and never repeats the raw arguments,
  /// which can hold secrets. The result is settled into [results] so the rest
  /// of the batch runs normally and the model reads the error in the next
  /// request.
  static void rejectMalformedArguments(
    List<ToolCall> calls,
    Map<String, ToolExecutionResult> results,
  ) {
    calls.removeWhere((call) {
      final parseError = call.argumentParseError;
      if (parseError == null) return false;
      results[call.id] = ToolExecutionResult.text(
        'Invalid tool arguments: $parseError Tool was not executed.',
        isError: true,
        errorCode: ToolResultErrorCode.invalidInput,
      );
      return true;
    });
  }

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
