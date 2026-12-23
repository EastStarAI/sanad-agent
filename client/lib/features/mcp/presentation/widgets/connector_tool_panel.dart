import 'package:flutter/material.dart';

import 'package:sanad_client/core/theme/app_typography.dart';
import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/presentation/connector_tool_labels.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The tools one connected connector (catalog or custom) contributes.
///
/// The panel lists the tools the server itself reports, with a plain-language
/// label beside the real name, the read/write hint, and one switch per tool,
/// plus a search field and a live count summary. The host owns reading,
/// writing, and failure state; the panel only renders it.
///
/// A failed read never empties the list: the previous tools stay on screen with
/// their switches disabled, so an unreachable server cannot silently change what
/// the user believes is enabled.
class ConnectorToolPanel extends StatefulWidget {
  const ConnectorToolPanel({
    super.key,
    required this.entryId,
    required this.connectorName,
    required this.selection,
    required this.tools,
    required this.disabledTools,
    required this.loading,
    required this.failed,
    required this.writesEnabled,
    required this.onRetry,
    required this.onToggleTool,
  });

  /// Stable identity used in this panel's widget keys.
  final String entryId;

  /// Display name of the connector whose tools these are.
  final String connectorName;

  /// The catalog selection that gates which tools are allowed.
  final ConnectorToolSelection selection;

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

  /// The bounded height of the separately scrollable tool list.
  ///
  /// A long server tool list never pushes the rest of the dialog away: the
  /// search field, summary, and status lines stay above this viewport and the
  /// rows scroll inside it.
  static const double maxListHeight = 320;

  @override
  State<ConnectorToolPanel> createState() => _ConnectorToolPanelState();
}

class _ConnectorToolPanelState extends State<ConnectorToolPanel> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  bool _isToolEnabled(String toolName) =>
      widget.selection.includes(toolName) &&
      !widget.disabledTools.contains(toolName);

  List<McpRuntimeTool> get _filteredTools {
    final needle = _query.trim().toLowerCase();
    if (needle.isEmpty) return widget.tools;
    return widget.tools
        .where(
          (tool) =>
              tool.name.toLowerCase().contains(needle) ||
              connectorToolLabel(tool.name).toLowerCase().contains(needle) ||
              tool.description.toLowerCase().contains(needle),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final filtered = _filteredTools;
    final enabledCount = filtered
        .where((tool) => _isToolEnabled(tool.name))
        .length;
    return Container(
      key: Key('connectors_tools_${widget.entryId}'),
      width: double.infinity,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              l10n.connectorsToolsTitle(widget.connectorName),
              style: theme.textTheme.titleSmall?.copyWith(
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextField(
            key: Key('connectors_tools_search_${widget.entryId}'),
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              hintText: l10n.connectorsToolsSearchHint,
              prefixIcon: const Icon(Icons.search, size: 18),
              suffixIcon: _query.isEmpty
                  ? null
                  : IconButton(
                      key: Key(
                        'connectors_tools_search_clear_${widget.entryId}',
                      ),
                      tooltip: l10n.connectorsClearSearch,
                      icon: const Icon(Icons.close, size: 16),
                      onPressed: () {
                        _searchController.clear();
                        setState(() => _query = '');
                      },
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            l10n.connectorsToolsSummary(filtered.length, enabledCount),
            key: Key('connectors_tools_summary_${widget.entryId}'),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          if (widget.loading)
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
          if (widget.failed)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Row(
                key: Key('connectors_tools_error_${widget.entryId}'),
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
                    key: Key('connectors_tools_retry_${widget.entryId}'),
                    onPressed: widget.onRetry,
                    child: Text(l10n.retry),
                  ),
                ],
              ),
            ),
          if (!widget.loading &&
              !widget.failed &&
              widget.tools.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                l10n.connectorsToolsEmpty,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (!widget.loading &&
              !widget.failed &&
              widget.tools.isNotEmpty &&
              filtered.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Text(
                l10n.connectorsToolsNoMatch(_query.trim()),
                key: Key('connectors_tools_no_match_${widget.entryId}'),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          if (filtered.isNotEmpty)
            ConstrainedBox(
              key: Key('connectors_tools_list_${widget.entryId}'),
              constraints: const BoxConstraints(
                maxHeight: ConnectorToolPanel.maxListHeight,
              ),
              // Every row is built inside the bounded viewport: a lazily built
              // list leaves offscreen toggles out of the inspected tree, so a
              // tester cannot target a tool it cannot see. The viewport keeps
              // the panel's height bounded either way.
              child: SingleChildScrollView(
                primary: false,
                padding: EdgeInsets.zero,
                child: Column(
                  children: [
                    for (final tool in filtered)
                      _ConnectorToolRow(
                    entryId: widget.entryId,
                    tool: tool,
                    enabled: _isToolEnabled(tool.name),
                        // A failed read leaves the last known state on screen
                        // but blocks writes: the panel cannot vouch for the
                        // server right now.
                        onChanged: widget.writesEnabled && !widget.failed && !widget.loading
                        ? (value) => widget.onToggleTool(tool.name, value)
                        : null,
                      ),
                  ],
                ),
              ),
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
