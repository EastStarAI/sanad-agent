import 'package:flutter/material.dart';

import 'package:sanad_client/core/presentation/widgets/segmented_pill_bar.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_categories.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_row_card.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_state_widgets.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/app_menu.dart';

/// Widest card column width below which the directory keeps one column.
const double _twoColumnMinWidth = 720;

/// The unified connectors directory: header actions, state and category
/// filters, then one section per category.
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
    this.catalogNotice,
    required this.category,
    required this.onQueryChanged,
    required this.onFilterChanged,
    required this.onCategoryChanged,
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

  /// A bounded notice shown above the list, or null. The directory stays
  /// interactive: it reports one unavailable source without hiding the rest.
  final Widget? catalogNotice;

  /// Selected category token, or null for every category.
  final String? category;

  final ValueChanged<String> onQueryChanged;
  final ValueChanged<ConnectorStateFilter> onFilterChanged;
  final ValueChanged<String?> onCategoryChanged;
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
    final categories = connectorCategoryTokens(items);
    final groups = groupConnectorItems(items, category: category);
    final searchField = TextField(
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
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
    final categoryFilter = _CategoryFilter(
      categories: categories,
      selected: category,
      onSelected: onCategoryChanged,
    );
    final addCustomServerButton = IconButton(
      key: const Key('connectors_add_custom_server'),
      tooltip: l10n.connectorsAddCustomServer,
      onPressed: onAddCustomServer,
      icon: const Icon(Icons.add_circle_outline),
    );
    final manageServersButton = IconButton(
      key: const Key('connectors_manage_custom_servers'),
      tooltip: l10n.connectorsManageServers,
      onPressed: onManageServers,
      icon: const Icon(Icons.tune_outlined),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              LayoutBuilder(
                builder: (context, constraints) {
                  if (SettingsLayout.isCompact(constraints.maxWidth)) {
                    // Compact: the search field owns the width and the header
                    // actions scroll on their own line instead of overflowing.
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        searchField,
                        const SizedBox(height: 8),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              categoryFilter,
                              const SizedBox(width: 4),
                              addCustomServerButton,
                              const SizedBox(width: 4),
                              manageServersButton,
                            ],
                          ),
                        ),
                      ],
                    );
                  }
                  return Row(
                    children: [
                      Expanded(child: searchField),
                      const SizedBox(width: 8),
                      categoryFilter,
                      const SizedBox(width: 4),
                      addCustomServerButton,
                      const SizedBox(width: 4),
                      manageServersButton,
                    ],
                  );
                },
              ),
              const SizedBox(height: 10),
              LayoutBuilder(
                builder: (context, constraints) {
                  final filterBar = SegmentedPillBar<ConnectorStateFilter>(
                    key: const Key('connectors_state_filter_btn'),
                    compact: true,
                    segments: [
                      for (final value in ConnectorStateFilter.values)
                        SegmentedPillSegment(
                          value: value,
                          label: connectorFilterLabel(l10n, value),
                        ),
                    ],
                    segmentKeyBuilder: (value) =>
                        Key('connectors_filter_${value.id}'),
                    selected: filter,
                    onSelected: onFilterChanged,
                  );
                  if (SettingsLayout.isCompact(constraints.maxWidth)) {
                    // Compact keeps the capsule reachable by scrolling
                    // instead of clipping it at the edge.
                    return SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: filterBar,
                    );
                  }
                  return Align(
                    alignment: AlignmentDirectional.center,
                    child: filterBar,
                  );
                },
              ),
              if (catalogNotice != null) ...[
                const SizedBox(height: 10),
                catalogNotice!,
              ],
            ],
          ),
        ),
        Expanded(
          child: groups.isEmpty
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
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final columns = constraints.maxWidth >= _twoColumnMinWidth
                        ? 2
                        : 1;
                    return ListView(
                      key: const Key('connectors_list'),
                      padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
                      children: [
                        for (var index = 0; index < groups.length; index++) ...[
                          if (index > 0) const SizedBox(height: 22),
                          ConnectorCategorySection(
                            group: groups[index],
                            columns: columns,
                            rowBuilder: (item) => ConnectorRowCard(
                              key: Key('connectors_card_${item.id}'),
                              item: item,
                              state:
                                  states[item.key] ?? ConnectorEntryState.idle,
                              onOpenDetail: () => onOpenDetail(item),
                              onShowTools: () => onShowTools(item),
                              onConnect: () => onConnect(item),
                              onRetryConnect: () => onRetryConnect(item),
                              onCancelAuthorization: () =>
                                  onCancelAuthorization(item),
                              onToggleEnabled: (enabled) =>
                                  onToggleEnabled(item, enabled),
                              onRevoke: () => onRevoke(item),
                              onRemove: () => onRemove(item),
                            ),
                          ),
                        ],
                      ],
                    );
                  },
                ),
        ),
      ],
    );
  }

  String _emptyMessage(AppLocalizations l10n) {
    if (query.trim().isNotEmpty) return l10n.connectorsSearchEmpty(query.trim());
    if (filter != ConnectorStateFilter.all) {
      return l10n.connectorsFilterEmpty(connectorFilterLabel(l10n, filter));
    }
    if (category != null) {
      return l10n.connectorsCategoryEmpty(
        connectorCategoryLabel(l10n, category!),
      );
    }
    return l10n.connectorsDirectoryEmpty;
  }
}

/// A compact category selector rendered as an icon in the header.
///
/// The row's other actions are icon buttons, so this one is too: the selected
/// category is never spelled inside the button, only in its menu and its
/// active-state mark.
class _CategoryFilter extends StatelessWidget {
  const _CategoryFilter({
    required this.categories,
    required this.selected,
    required this.onSelected,
  });

  final List<String> categories;
  final String? selected;
  final ValueChanged<String?> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final scheme = Theme.of(context).colorScheme;
    final isActive = selected != null;

    return AppMenuButton<String>(
      key: const Key('connectors_category_filter_btn'),
      tooltip: l10n.connectorsCategoryFilter,
      icon: Badge(
        isLabelVisible: isActive,
        smallSize: 6,
        backgroundColor: scheme.onSurface,
        child: Icon(isActive ? Icons.filter_alt : Icons.filter_alt_outlined),
      ),
      iconColor: isActive ? scheme.onSurface : null,
      onSelected: (value) => onSelected(value.isEmpty ? null : value),
      menuBuilder: (context) => AppMenu<String>(
        entries: [
          AppMenuItem<String>(
            key: const Key('connectors_category_filter_all'),
            value: '',
            label: l10n.connectorsCategoryAll,
          ),
          for (final token in categories)
            AppMenuItem<String>(
              key: Key('connectors_category_filter_$token'),
              value: token,
              label: connectorCategoryLabel(l10n, token),
            ),
        ],
      ),
    );
  }
}
