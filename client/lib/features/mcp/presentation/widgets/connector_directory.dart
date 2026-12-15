import 'package:flutter/material.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_state_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

enum _ConnectorRowAction { showTools, signOut, remove }

/// The unified connectors list: header actions, state filters, and one compact
/// row per catalog connector or custom server.
///
/// The host owns reads, writes, and every per-entry state; this library renders
/// that state and reports typed callbacks, so no connector state is duplicated
/// between the directory and the screen hosting it.
class ConnectorDirectory extends StatelessWidget {
  const ConnectorDirectory({
    super.key,
    required this.items,
    required this.states,
    required this.query,
    required this.searchController,
    required this.filter,
    required this.onQueryChanged,
    required this.onFilterChanged,
    required this.onAddCustomServer,
    required this.onManageServers,
    required this.onOpenDetail,
    required this.onShowTools,
    required this.onConnect,
    required this.onRetryConnect,
    required this.onCancelAuthorization,
    required this.onToggleEnabled,
    required this.onRevoke,
    required this.onRemove,
  });

  /// The ordered, filtered entries.
  final List<ConnectorListItem> items;

  /// Per-entry state keyed by [ConnectorListItem.key].
  final Map<String, ConnectorEntryState> states;
  final String query;
  final TextEditingController searchController;
  final ConnectorStateFilter filter;
  final ValueChanged<String> onQueryChanged;
  final ValueChanged<ConnectorStateFilter> onFilterChanged;
  final VoidCallback onAddCustomServer;
  final VoidCallback onManageServers;
  final ValueChanged<ConnectorListItem> onOpenDetail;
  final ValueChanged<ConnectorListItem> onShowTools;
  final ValueChanged<ConnectorListItem> onConnect;
  final ValueChanged<ConnectorListItem> onRetryConnect;
  final ValueChanged<ConnectorListItem> onCancelAuthorization;
  final void Function(ConnectorListItem item, bool enabled) onToggleEnabled;
  final ValueChanged<ConnectorListItem> onRevoke;
  final ValueChanged<ConnectorListItem> onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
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
                  const SizedBox(width: 8),
                  FilledButton.tonalIcon(
                    key: const Key('connectors_add_custom_server'),
                    onPressed: onAddCustomServer,
                    icon: const Icon(Icons.add, size: 18),
                    label: Text(l10n.connectorsAddCustomServer),
                  ),
                  const SizedBox(width: 4),
                  IconButton(
                    key: const Key('connectors_manage_custom_servers'),
                    tooltip: l10n.connectorsManageServers,
                    onPressed: onManageServers,
                    icon: const Icon(Icons.tune_outlined),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: SegmentedButton<ConnectorStateFilter>(
                    key: const Key('connectors_state_filter_btn'),
                    segments: [
                      ButtonSegment(
                        value: ConnectorStateFilter.all,
                        label: Text(
                          l10n.connectorsFilterAll,
                          key: const Key('connectors_filter_all'),
                        ),
                      ),
                      ButtonSegment(
                        value: ConnectorStateFilter.connected,
                        label: Text(
                          l10n.connectorsStateConnected,
                          key: const Key('connectors_filter_connected'),
                        ),
                      ),
                      ButtonSegment(
                        value: ConnectorStateFilter.needsAttention,
                        label: Text(
                          l10n.connectorsFilterNeedsAttention,
                          key: const Key('connectors_filter_needs_attention'),
                        ),
                      ),
                      ButtonSegment(
                        value: ConnectorStateFilter.notConnected,
                        label: Text(
                          l10n.connectorsStateNotConnected,
                          key: const Key('connectors_filter_not_connected'),
                        ),
                      ),
                    ],
                    selected: {filter},
                    showSelectedIcon: false,
                    onSelectionChanged: (selection) =>
                        onFilterChanged(selection.first),
                  ),
                ),
              ),
            ],
          ),
        ),
        Expanded(
          child: items.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 28),
                    child: Text(
                      _emptyMessage(l10n),
                      textAlign: TextAlign.center,
                      style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView.separated(
                  key: const Key('connectors_list'),
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                  itemCount: items.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 10),
                  itemBuilder: (context, index) {
                    final item = items[index];
                    return ConnectorRowCard(
                      key: Key('connectors_card_${item.id}'),
                      item: item,
                      state: states[item.key] ?? ConnectorEntryState.idle,
                      onOpenDetail: () => onOpenDetail(item),
                      onShowTools: () => onShowTools(item),
                      onConnect: () => onConnect(item),
                      onRetryConnect: () => onRetryConnect(item),
                      onCancelAuthorization: () => onCancelAuthorization(item),
                      onToggleEnabled: (enabled) =>
                          onToggleEnabled(item, enabled),
                      onRevoke: () => onRevoke(item),
                      onRemove: () => onRemove(item),
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _emptyMessage(AppLocalizations l10n) {
    if (query.trim().isNotEmpty) return l10n.connectorsSearchEmpty(query.trim());
    if (filter != ConnectorStateFilter.all) return l10n.connectorsFilterEmpty;
    return l10n.connectorsDirectoryEmpty;
  }
}

/// One compact row card: identity, source badge, state, tools summary, and
/// inline controls with an overflow menu. Tapping the row opens the detail.
class ConnectorRowCard extends StatelessWidget {
  const ConnectorRowCard({
    super.key,
    required this.item,
    required this.state,
    required this.onOpenDetail,
    required this.onShowTools,
    required this.onConnect,
    required this.onRetryConnect,
    required this.onCancelAuthorization,
    required this.onToggleEnabled,
    required this.onRevoke,
    required this.onRemove,
  });

  final ConnectorListItem item;
  final ConnectorEntryState state;
  final VoidCallback onOpenDetail;
  final VoidCallback onShowTools;
  final VoidCallback onConnect;
  final VoidCallback onRetryConnect;
  final VoidCallback onCancelAuthorization;
  final ValueChanged<bool> onToggleEnabled;
  final VoidCallback onRevoke;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final stateLabel = connectorItemStateLabel(l10n, item);
    final stateColor = connectorStateColor(theme, item, state);
    final showConnect =
        item.source == ConnectorSource.catalog &&
        (item.connectionState == ConnectorConnectionState.notConnected ||
            item.connectionState == ConnectorConnectionState.authorizationRequired ||
            state.failure != null);
    final busy = state.connecting || state.authorizing;
    final connectLabel = busy
        ? l10n.connectorsConnecting
        : item.connectionState == ConnectorConnectionState.notConnected
        ? l10n.connectorsConnect
        : l10n.connectorsReconnect;
    final showToolsSummary =
        item.installed &&
        state.tools.loaded &&
        !state.tools.failed &&
        state.tools.tools.isNotEmpty;
    final canShowTools = item.installed;
    final canSignOut =
        item.source == ConnectorSource.catalog &&
        item.catalogEntry?.authorization.needsBrowserConsent == true &&
        item.installed;
    final canRemove = item.installed && item.config != null;
    final hasMenu = canShowTools || canSignOut || canRemove;

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: '${item.name}, $stateLabel',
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
              key: Key('connectors_entry_${item.id}'),
              borderRadius: BorderRadius.circular(12),
              onTap: onOpenDetail,
              child: Padding(
                padding: const EdgeInsets.all(12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ConnectorBrandIcon(
                          connectorId: item.catalogEntry?.id ?? item.id,
                          name: item.name,
                          declaredIcon: item.catalogEntry?.declaredIcon,
                          size: 36,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Expanded(
                                    child: Text(
                                      item.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.titleMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  ConnectorSourceBadge(
                                    key: Key(
                                      'connectors_source_badge_${item.id}',
                                    ),
                                    source: item.source,
                                  ),
                                ],
                              ),
                              if (item.description.isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  item.description,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: theme.colorScheme.onSurfaceVariant,
                                  ),
                                ),
                              ],
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 10,
                                runSpacing: 4,
                                crossAxisAlignment: WrapCrossAlignment.center,
                                children: [
                                  ConnectorStateIndicator(
                                    key: Key('connectors_state_${item.id}'),
                                    label: stateLabel,
                                    color: stateColor,
                                  ),
                                  if (showToolsSummary)
                                    Text(
                                      l10n.connectorsToolsSummary(
                                        state.tools.tools.length,
                                        connectorEnabledToolCount(item, state),
                                      ),
                                      key: Key('connectors_tools_summary_row_${item.id}'),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: theme
                                                .colorScheme
                                                .onSurfaceVariant,
                                          ),
                                    ),
                                ],
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        if (item.installed) ...[
                          Semantics(
                            excludeSemantics: true,
                            label: item.enabled
                                ? '${l10n.mcpDisable} ${item.name}'
                                : '${l10n.mcpEnable} ${item.name}',
                            toggled: item.enabled,
                            child: Switch(
                              key: Key('connectors_enabled_${item.id}'),
                              value: item.enabled,
                              onChanged: item.config == null
                                  ? null
                                  : onToggleEnabled,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            item.enabled ? l10n.mcpEnabled : l10n.mcpDisabled,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const Spacer(),
                        if (showConnect) ...[
                          FilledButton.tonal(
                            key: Key('connectors_connect_${item.id}'),
                            onPressed: busy ? null : onConnect,
                            child: Text(connectLabel),
                          ),
                          if (hasMenu) const SizedBox(width: 4),
                        ],
                        if (hasMenu)
                          PopupMenuButton<_ConnectorRowAction>(
                            key: Key('connectors_overflow_${item.id}'),
                            tooltip: l10n.connectorsMoreActions,
                            onSelected: (action) => switch (action) {
                              _ConnectorRowAction.showTools => onShowTools(),
                              _ConnectorRowAction.signOut => onRevoke(),
                              _ConnectorRowAction.remove => onRemove(),
                            },
                            itemBuilder: (context) => [
                              if (canShowTools)
                                PopupMenuItem(
                                  key: Key(
                                    'connectors_menu_show_tools_${item.id}',
                                  ),
                                  value: _ConnectorRowAction.showTools,
                                  child: ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    dense: true,
                                    leading: const Icon(
                                      Icons.visibility_outlined,
                                      size: 18,
                                    ),
                                    title: Text(l10n.connectorsShowTools),
                                  ),
                                ),
                              if (canSignOut)
                                PopupMenuItem(
                                  key: Key(
                                    'connectors_menu_sign_out_${item.id}',
                                  ),
                                  value: _ConnectorRowAction.signOut,
                                  child: ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    dense: true,
                                    leading: const Icon(
                                      Icons.link_off,
                                      size: 18,
                                    ),
                                    title: Text(l10n.connectorsSignOut),
                                  ),
                                ),
                              if (canRemove)
                                PopupMenuItem(
                                  key: Key(
                                    'connectors_menu_remove_${item.id}',
                                  ),
                                  value: _ConnectorRowAction.remove,
                                  child: ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    dense: true,
                                    leading: Icon(
                                      Icons.delete_outline,
                                      size: 18,
                                      color: theme.colorScheme.error,
                                    ),
                                    title: Text(
                                      l10n.mcpRemove,
                                      style: TextStyle(
                                        color: theme.colorScheme.error,
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (state.authorizing)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Row(
                  key: Key('connectors_authorizing_${item.id}'),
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
                      key: Key('connectors_cancel_auth_${item.id}'),
                      onPressed: onCancelAuthorization,
                      child: Text(l10n.connectorsCancelAuthorization),
                    ),
                  ],
                ),
              ),
            if (state.failure != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 12),
                child: Row(
                  key: Key('connectors_error_${item.id}'),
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
                      key: Key('connectors_retry_${item.id}'),
                      onPressed: state.connecting ? null : onRetryConnect,
                      child: Text(l10n.retry),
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
