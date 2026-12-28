import '../core/models/tool_call.dart';

class ToolConcurrencyEvaluator {
  /// Evaluates tool call batches to safely execute compatible tools concurrently.
  /// Interactive tools (system_ask_user), terminal execution (shell_execute),
  /// and overlapping file operation paths trigger a sequential execution fallback.
  ///
  /// The deferred-tool lookups (`tool_search`, `tool_describe`) are parallel
  /// safe because they only read the registry. `tool_call` is deliberately
  /// absent: it wraps a deferred tool whose own concurrency is unknown, so it
  /// always takes the sequential fallback.
  static bool shouldParallelizeToolBatch(List<ToolCall> toolCalls) {
    if (toolCalls.length <= 1) return false;

    const neverParallelTools = {'system_ask_user', 'system_secrets'};
    const parallelSafeTools = {
      'tool_search',
      'tool_describe',
      'web_search',
      'web_fetch',
      'search_glob',
      'search_grep',
    };
    const pathScopedTools = {'file_read', 'file_write', 'file_edit'};

    final reservedPaths = <String>{};

    for (final tc in toolCalls) {
      // system_secrets never runs in parallel at all: save and delete are
      // permissioned mutations, and every action takes the sequential path
      // (not in parallelSafeTools); the explicit check pins the intent.
      if (neverParallelTools.contains(tc.name)) {
        return false;
      }

      if (pathScopedTools.contains(tc.name)) {
        final path = tc.arguments['path']?.toString();
        if (path == null || path.isEmpty) {
          return false;
        }
        if (reservedPaths.contains(path)) {
          return false;
        }
        reservedPaths.add(path);
        continue;
      }

      if (!parallelSafeTools.contains(tc.name)) {
        return false;
      }
    }

    return true;
  }
}
