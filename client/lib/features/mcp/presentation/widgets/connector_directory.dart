import 'package:flutter/material.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_authorization_section.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_tool_panel.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The tools state the host owns for one expanded connector.
class ConnectorToolsView {
  const ConnectorToolsView({
    this.tools = const <McpRuntimeTool>[],
    this.loading = false,
    this.failed = false,
  });

  static const ConnectorToolsView idle = ConnectorToolsView();

  final List<McpRuntimeTool> tools;
  final bool loading;
  final bool failed;
}

/// Everything the directory needs to render one connector, besides the entry.
class ConnectorEntryState {
  const ConnectorEntryState({
    this.config,
    this.tools = ConnectorToolsView.idle,
    this.expanded = false,
    this.connecting = false,
    this.authorizing = false,
    this.failure,
  });

  static const ConnectorEntryState idle = ConnectorEntryState();

  /// The daemon configuration backing this entry, when it is installed.
  final McpServerConfig? config;

  final ConnectorToolsView tools;
  final bool expanded;
  final bool connecting;

  /// Whether a browser sign-in is in flight for this entry.
  final bool authorizing;

  /// A bounded, already-localized failure message for this entry.
  final String? failure;

  ConnectorEntryState copyWith({
    McpServerConfig? config,
    ConnectorToolsView? tools,
    bool? expanded,
    bool? connecting,
    bool? authorizing,
    String? failure,
    bool clearFailure = false,
    bool clearConfig = false,
  }) => ConnectorEntryState(
    config: clearConfig ? null : config ?? this.config,
    tools: tools ?? this.tools,
    expanded: expanded ?? this.expanded,
    connecting: connecting ?? this.connecting,
    authorizing: authorizing ?? this.authorizing,
    failure: clearFailure ? null : failure ?? this.failure,
  );
}

/// The connector directory: search, outcome groups, and one card per entry.
///
/// The host owns reads, writes, and every per-entry state; this library renders
/// that state and reports typed callbacks, so no connector state is duplicated
/// between the directory and the screen hosting it.
class ConnectorDirectory extends StatelessWidget {
  const ConnectorDirectory({
    super.key,
    required this.entries,
    required this.states,
    required this.query,
    required this.searchController,
    required this.onQueryChanged,
    required this.onConnect,
    required this.onToggleExpanded,
    required this.onRetryConnect,
    required this.onCancelAuthorization,
    required this.onRetryTools,
    required this.onToggleTool,
    required this.onToggleEnabled,
    required this.onRemove,
    required this.onReauthorize,
    required this.onRevoke,
  });

  /// The entries matching the current search, in catalog order.
  final List<ConnectorCatalogEntrySummary> entries;

  final Map<String, ConnectorEntryState> states;
  final String query;
  final TextEditingController searchController;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<ConnectorCatalogEntrySummary> onConnect;
  final ValueChanged<ConnectorCatalogEntrySummary> onToggleExpanded;
  final ValueChanged<ConnectorCatalogEntrySummary> onRetryConnect;
  final ValueChanged<ConnectorCatalogEntrySummary> onCancelAuthorization;
  final ValueChanged<ConnectorCatalogEntrySummary> onRetryTools;
  final void Function(ConnectorCatalogEntrySummary entry, String tool, bool enabled)
  onToggleTool;
  final void Function(ConnectorCatalogEntrySummary entry, bool enabled) onToggleEnabled;
  final ValueChanged<ConnectorCatalogEntrySummary> onRemove;
  final ValueChanged<ConnectorCatalogEntrySummary> onReauthorize;
  final ValueChanged<ConnectorCatalogEntrySummary> onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final grouped = <ConnectorOutcomeGroup, List<ConnectorCatalogEntrySummary>>{};
    for (final entry in entries) {
      grouped.putIfAbsent(entry.outcomeGroup, () => []).add(entry);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 12),
          child: TextField(
            key: const Key('connectors_search'),
            controller: searchController,
            onChanged: onQueryChanged,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              isDense: true,
              hintText: l10n.connectorsSearchHint,
              prefixIcon: const Icon(Icons.search, size: 20),
              suffixIcon: query.isEmpty
                  ? null
                  : IconButton(
                      key: const Key('connectors_search_clear'),
                      tooltip: l10n.connectorsClearSearch,
                      icon: const Icon(Icons.close, size: 18),
                      onPressed: () {
                        searchController.clear();
                        onQueryChanged('');
                      },
                    ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ),
        Expanded(
          child: entries.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Text(
                      query.trim().isEmpty
                          ? l10n.connectorsDirectoryEmpty
                          : l10n.connectorsSearchEmpty(query.trim()),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView(
                  key: const Key('connectors_directory'),
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  children: [
                    for (final group in ConnectorOutcomeGroup.values)
                      if (grouped[group] case final members?) ...[
                        _GroupLabel(
                          group: group,
                          label: connectorGroupLabel(l10n, group),
                        ),
                        for (final entry in members)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 12),
                            child: ConnectorEntryCard(
                              entry: entry,
                              state: states[entry.id] ?? ConnectorEntryState.idle,
                              onConnect: () => onConnect(entry),
                              onToggleExpanded: () => onToggleExpanded(entry),
                              onRetryConnect: () => onRetryConnect(entry),
                              onCancelAuthorization: () =>
                                  onCancelAuthorization(entry),
                              onRetryTools: () => onRetryTools(entry),
                              onToggleTool: (tool, enabled) =>
                                  onToggleTool(entry, tool, enabled),
                              onToggleEnabled: (enabled) =>
                                  onToggleEnabled(entry, enabled),
                              onRemove: () => onRemove(entry),
                              onReauthorize: () => onReauthorize(entry),
                              onRevoke: () => onRevoke(entry),
                            ),
                          ),
                      ],
                  ],
                ),
        ),
      ],
    );
  }
}

/// The localized heading of one outcome group.
String connectorGroupLabel(AppLocalizations l10n, ConnectorOutcomeGroup group) =>
    switch (group) {
      ConnectorOutcomeGroup.mailCalendar => l10n.connectorsGroupMailCalendar,
      ConnectorOutcomeGroup.filesAndDocs => l10n.connectorsGroupFilesDocs,
      ConnectorOutcomeGroup.chat => l10n.connectorsGroupChat,
      ConnectorOutcomeGroup.workTracking => l10n.connectorsGroupWorkTracking,
      ConnectorOutcomeGroup.code => l10n.connectorsGroupCode,
      ConnectorOutcomeGroup.data => l10n.connectorsGroupData,
    };

/// The localized state label of one catalog entry.
String connectorStateLabel(
  AppLocalizations l10n,
  ConnectorConnectionState state,
) => switch (state) {
  ConnectorConnectionState.notConnected => l10n.connectorsStateNotConnected,
  ConnectorConnectionState.connected => l10n.connectorsStateConnected,
  ConnectorConnectionState.disabled => l10n.connectorsStateDisabled,
  ConnectorConnectionState.authorizationRequired =>
    l10n.connectorsStateAuthorizationRequired,
};

class _GroupLabel extends StatelessWidget {
  const _GroupLabel({required this.group, required this.label});

  final ConnectorOutcomeGroup group;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      key: Key('connectors_group_${group.id}'),
      padding: const EdgeInsets.fromLTRB(4, 16, 4, 8),
      child: Text(
        label,
        style: TextStyle(
          color: theme.colorScheme.onSurfaceVariant,
          fontSize: 12,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.4,
        ),
      ),
    );
  }
}

/// One connector card: identity, connection state, and its tools when expanded.
class ConnectorEntryCard extends StatelessWidget {
  const ConnectorEntryCard({
    super.key,
    required this.entry,
    required this.state,
    required this.onConnect,
    required this.onToggleExpanded,
    required this.onRetryConnect,
    required this.onCancelAuthorization,
    required this.onRetryTools,
    required this.onToggleTool,
    required this.onToggleEnabled,
    required this.onRemove,
    required this.onReauthorize,
    required this.onRevoke,
  });

  final ConnectorCatalogEntrySummary entry;
  final ConnectorEntryState state;
  final VoidCallback onConnect;
  final VoidCallback onToggleExpanded;
  final VoidCallback onRetryConnect;
  final VoidCallback onCancelAuthorization;
  final VoidCallback onRetryTools;
  final void Function(String tool, bool enabled) onToggleTool;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onRemove;
  final VoidCallback onReauthorize;
  final VoidCallback onRevoke;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final installed = entry.connectionState.isInstalled;
    final enabled = state.config?.enabled ?? true;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '${entry.name}, ${connectorStateLabel(l10n, entry.connectionState)}',
      child: Container(
        decoration: BoxDecoration(
          color: theme.colorScheme.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: theme.colorScheme.outline.withValues(alpha: 0.12),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            InkWell(
              key: Key('connectors_entry_${entry.id}'),
              borderRadius: BorderRadius.circular(12),
              onTap: installed ? onToggleExpanded : null,
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ConnectorBrandIcon(
                      connectorId: entry.id,
                      name: entry.name,
                      declaredIcon: entry.declaredIcon,
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            entry.name,
                            style: theme.textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            entry.description,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              _StateChip(
                                key: Key('connectors_state_${entry.id}'),
                                label: connectorStateLabel(
                                  l10n,
                                  entry.connectionState,
                                ),
                                emphasized:
                                    entry.connectionState ==
                                    ConnectorConnectionState.connected,
                              ),
                              if (installed && !enabled)
                                _StateChip(label: l10n.mcpDisabled),
                            ],
                          ),
                          if (entry.displayedScopes.values.isNotEmpty)
                            ConnectorScopesView(entry: entry),
                          if (!installed) ConnectorRedirectNote(entry: entry),
                          if (!installed && entry.setupNote != null) ...[
                            const SizedBox(height: 10),
                            Text(
                              l10n.connectorsSetupNote,
                              style: theme.textTheme.labelMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              entry.setupNote!,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    if (!installed ||
                        entry.connectionState ==
                            ConnectorConnectionState.authorizationRequired)
                      FilledButton.tonal(
                        key: Key('connectors_connect_${entry.id}'),
                        onPressed: state.connecting || state.authorizing
                            ? null
                            : onConnect,
                        child: Text(
                          state.connecting || state.authorizing
                              ? l10n.connectorsConnecting
                              : l10n.connectorsConnect,
                        ),
                      )
                    else
                      TextButton(
                        key: Key('connectors_toggle_tools_${entry.id}'),
                        onPressed: onToggleExpanded,
                        child: Text(
                          state.expanded
                              ? l10n.connectorsHideTools
                              : l10n.connectorsShowTools,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            if (state.authorizing)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Row(
                  key: Key('connectors_authorizing_${entry.id}'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        l10n.connectorsAuthorizing,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                    TextButton(
                      key: Key('connectors_cancel_auth_${entry.id}'),
                      onPressed: onCancelAuthorization,
                      child: Text(l10n.connectorsCancelAuthorization),
                    ),
                  ],
                ),
              ),
            if (state.failure != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                child: Row(
                  key: Key('connectors_error_${entry.id}'),
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.error_outline,
                      size: 18,
                      color: theme.colorScheme.error,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        state.failure!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.error,
                        ),
                      ),
                    ),
                    TextButton(
                      key: Key('connectors_retry_${entry.id}'),
                      onPressed: state.connecting ? null : onRetryConnect,
                      child: Text(l10n.retry),
                    ),
                  ],
                ),
              ),
            if (state.expanded && installed)
              ConnectorToolPanel(
                entry: entry,
                tools: state.tools.tools,
                disabledTools:
                    state.config?.disabledTools.toSet() ?? const <String>{},
                loading: state.tools.loading,
                failed: state.tools.failed,
                writesEnabled: enabled,
                onRetry: onRetryTools,
                onToggleTool: onToggleTool,
              ),
            if (state.expanded && installed)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (entry.connectionState == ConnectorConnectionState.connected &&
                        entry.postConnect != null) ...[
                      Text(
                        l10n.connectorsPostConnect,
                        style: theme.textTheme.labelMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        entry.postConnect!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                    if (entry.authorization.needsBrowserConsent)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: ConnectorAuthorizationActions(
                          entry: entry,
                          busy: state.connecting || state.authorizing,
                          onReauthorize: onReauthorize,
                          onRevoke: onRevoke,
                        ),
                      ),
                    Row(
                      children: [
                        Semantics(
                          excludeSemantics: true,
                          label: enabled
                              ? '${l10n.mcpDisable} ${entry.name}'
                              : '${l10n.mcpEnable} ${entry.name}',
                          toggled: enabled,
                          child: Switch(
                            key: Key('connectors_enabled_${entry.id}'),
                            value: enabled,
                            onChanged: onToggleEnabled,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Text(
                          enabled ? l10n.mcpEnabled : l10n.mcpDisabled,
                          style: theme.textTheme.bodySmall,
                        ),
                        const Spacer(),
                        TextButton.icon(
                          key: Key('connectors_remove_${entry.id}'),
                          onPressed: onRemove,
                          icon: const Icon(Icons.delete_outline, size: 18),
                          label: Text(l10n.mcpRemove),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _StateChip extends StatelessWidget {
  const _StateChip({super.key, required this.label, this.emphasized = false});

  final String label;
  final bool emphasized;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: emphasized
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: emphasized
              ? theme.colorScheme.onPrimaryContainer
              : theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
