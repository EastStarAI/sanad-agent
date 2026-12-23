import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';

/// The selection to send with a tool write, or null to keep the stored one.
///
/// Disabling a tool only adds its exact name to `disabledTools`, so a
/// connector keeps receiving tools it gains later. Enabling a tool the
/// selection excludes pins an explicit include list of exactly the tools the
/// user now sees enabled, because an include pattern can never be widened by a
/// narrower exclude.
ConnectorToolSelection? selectionAfterEnabling({
  required ConnectorToolSelection toolSelection,
  required List<McpRuntimeTool> tools,
  required String toolName,
  required bool enabled,
  required List<String> disabledTools,
}) {
  if (!enabled) return null;
  if (toolSelection.includes(toolName)) return null;
  final enabledNames = <String>{
    for (final tool in tools)
      if (toolSelection.includes(tool.name) &&
          !disabledTools.contains(tool.name))
        tool.name,
    toolName,
  }.toList()..sort();
  return ConnectorToolSelection(include: enabledNames);
}
