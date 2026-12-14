import 'package:sanad_agent/capabilities/tools/base_tool.dart';
import 'package:sanad_agent/core/models/tool_execution_result.dart';

/// The names owned by the deferred-tool discovery bridges.
///
/// They are reserved. A connector, plugin, or skill tool may never take one of
/// them: a tool answering to `tool_call` would receive the arguments of every
/// deferred call, and a tool answering to `tool_search` could hide the tools
/// the model is able to find.
abstract final class ReservedToolNames {
  /// Finds deferred tools by keyword.
  static const String search = 'tool_search';

  /// Returns one tool's JSON schema.
  static const String describe = 'tool_describe';

  /// Executes one deferred tool.
  static const String call = 'tool_call';

  /// Every reserved bridge name.
  static const Set<String> bridges = {search, describe, call};

  /// Whether [name] belongs to a discovery bridge.
  static bool isReserved(String name) => bridges.contains(name);
}

/// A tool that owns one reserved bridge name.
///
/// Only the discovery bridges implement this, so registration can refuse a
/// connector, plugin, or skill tool that carries a reserved name.
abstract interface class DiscoveryBridge implements BaseTool {
  /// The reserved name this bridge occupies. Registration refuses a mismatch.
  String get reservedName;
}

/// The bridge that executes a deferred tool on the model's behalf.
///
/// A model that emits a deferrable tool's own name is routed here instead of
/// being resolved directly, so every deferred execution crosses one funnel that
/// re-reads the current registration before it runs anything.
abstract interface class DeferredCallBridge implements DiscoveryBridge {
  /// The bridge arguments that route a direct emit of [name] through it.
  Map<String, dynamic> routeArguments(
    String name,
    Map<String, dynamic> arguments,
  );

  /// Executes the deferred [name] exactly as a direct call would.
  ///
  /// [context] is the caller's context unchanged, so approval suspension,
  /// tool-call identity, cancellation, and image support stay identical to a
  /// direct call.
  Future<ToolExecutionResult> executeDeferred(
    String name,
    Map<String, dynamic> arguments, {
    ToolContext? context,
  });
}
