import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/presentation/connector_tool_labels.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The tools one connected catalog connector contributes.
///
/// The panel lists the tools the server itself reports, with a plain-language
/// label beside the real name, the read/write hint, and one switch per tool.
/// The host owns reading, writing, and failure state; the panel only renders it.
///
/// A failed read never empties the list: the previous tools stay on screen with
/// their switches disabled, so an unreachable server cannot silently change what
/// the user believes is enabled.
class ConnectorToolPanel extends StatelessWidget {
  const ConnectorToolPanel({
    super.key,
    required this.entry,
    required this.tools,
    required this.disabledTools,
    required this.loading,
    required this.failed,
    required this.writesEnabled,
    required this.onRetry,
    required this.onToggleTool,
  });

  final ConnectorCatalogEntrySummary entry;

  /// The tools the server reported, in server order.
  final List<McpRuntimeTool> tools;

  /// Exact tool names the connector configuration disables.
  final Set<String> disabledTools;

  final bool loading;
  final bool failed;

  /// Whether a switch may write right now (device online, no pending write).
  final bool writesEnabled;

  final VoidCallback onRetry;
  final void Function(String toolName, bool enabled) onToggleTool;

  bool _isToolEnabled(String toolName) =>
      entry.toolSelection.includes(toolName) && !disabledTools.contains(toolName);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Container(
      key: Key('connectors_tools_${entry.id}'),
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Divider(
            color: theme.colorScheme.outline.withValues(alpha: 0.12),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 12, bottom: 4),
            child: Text(
              l10n.connectorsToolsTitle(entry.name),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          if (loading)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                children: [
                  const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                  const SizedBox(width: 12),
                  Text(
                    l10n.connectorsToolsLoading,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          if (failed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                key: Key('connectors_tools_error_${entry.id}'),
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    Icons.cloud_off_outlined,
                    size: 18,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      l10n.connectorsToolsFailed,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.error,
                      ),
                    ),
                  ),
                  TextButton(
                    key: Key('connectors_tools_retry_${entry.id}'),
                    onPressed: onRetry,
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          if (!loading && !failed && tools.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                l10n.connectorsToolsEmpty,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          for (final tool in tools)
            _ConnectorToolRow(
              entryId: entry.id,
              tool: tool,
              enabled: _isToolEnabled(tool.name),
              // A failed read leaves the last known state on screen but blocks
              // writes: the panel cannot vouch for the server right now.
              onChanged: writesEnabled && !failed
                  ? (value) => onToggleTool(tool.name, value)
                  : null,
            ),
        ],
      ),
    );
  }
}

class _ConnectorToolRow extends StatelessWidget {
  const _ConnectorToolRow({
    required this.entryId,
    required this.tool,
    required this.enabled,
    required this.onChanged,
  });

  final String entryId;
  final McpRuntimeTool tool;
  final bool enabled;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final access = connectorToolAccess(tool.name);
    final isRead = access == ConnectorToolAccess.read;
    return Padding(
      key: Key('connectors_tool_$entryId${tool.name}'),
      padding: const EdgeInsets.only(top: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  connectorToolLabel(tool.name),
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 2),
                Text(
                  tool.name,
                  style: AppTypography.mono(
                    textStyle: theme.textTheme.bodySmall,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                if (tool.description.trim().isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    tool.description,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(height: 6),
                Container(
                  key: Key('connectors_tool_access_$entryId${tool.name}'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 4,
                  ),
                  decoration: BoxDecoration(
                    color: isRead
                        ? theme.colorScheme.primaryContainer
                        : theme.colorScheme.surfaceContainerHighest,
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Text(
                    isRead ? l10n.connectorsToolRead : l10n.connectorsToolWrite,
                    style: theme.textTheme.labelSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                      color: isRead
                          ? theme.colorScheme.onPrimaryContainer
                          : theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Semantics(
            excludeSemantics: true,
            label: enabled
                ? l10n.connectorsToolDisable(connectorToolLabel(tool.name))
                : l10n.connectorsToolEnable(connectorToolLabel(tool.name)),
            toggled: enabled,
            child: Switch(
              key: Key('connectors_tool_toggle_$entryId${tool.name}'),
              value: enabled,
              onChanged: onChanged,
            ),
          ),
        ],
      ),
    );
  }
}
