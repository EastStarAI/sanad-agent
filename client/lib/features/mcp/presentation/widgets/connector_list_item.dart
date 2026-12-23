import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_server_config.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';

/// Where one connector row comes from.
enum ConnectorSource {
  catalog('catalog'),
  custom('custom');

  const ConnectorSource(this.id);

  /// Stable, locale-independent identity used by keys and automation.
  final String id;
}

/// The segmented state filter over the unified connectors list.
enum ConnectorStateFilter {
  all('all'),
  connected('connected'),
  needsAttention('needs_attention'),
  notConnected('not_connected');

  const ConnectorStateFilter(this.id);

  /// Stable, locale-independent identity used by keys and automation.
  final String id;
}

/// The fixed ordering bucket of one connector row.
///
/// Needs attention always renders first. Disabled connectors are installed but
/// not connected, so they fold into [notConnected]; [needsAttention] stays
/// reserved for entries in error, authorization required, or sign-in in flight.
enum ConnectorStateBucket {
  needsAttention,
  connected,
  notConnected,
}

/// One unified row: a catalog connector or a hand-configured custom server.
class ConnectorListItem {
  const ConnectorListItem({
    required this.key,
    required this.id,
    required this.name,
    required this.description,
    required this.source,
    required this.connectionState,
    required this.installed,
    required this.enabled,
    this.category = '',
    this.catalogEntry,
    this.config,
  });

  /// Normalized identity used for state/config maps and lookup.
  final String key;

  /// Stable display identity used in widget keys: catalog id or server name.
  final String id;

  final String name;
  final String description;
  final ConnectorSource source;

  /// The daemon category token of a catalog entry; empty for custom servers.
  final String category;
  final ConnectorConnectionState connectionState;
  final bool installed;
  final bool enabled;
  final ConnectorCatalogEntrySummary? catalogEntry;
  final McpServerConfig? config;

  bool get isCustom => source == ConnectorSource.custom;

  /// The tool selection this item's catalog entry declares, if any.
  ConnectorToolSelection get toolSelection =>
      catalogEntry?.toolSelection ?? ConnectorToolSelection.all;

  /// The curated popularity rank of this row's catalog entry, if any.
  int? get rank => catalogEntry?.rank;

  /// The daemon server name used for inspect/save/remove commands.
  String get serverName =>
      catalogEntry?.id ??
      (config?.name.trim().isNotEmpty == true ? config!.name.trim() : id);

  bool matchesQuery(String query) {
    final needle = query.trim().toLowerCase();
    if (needle.isEmpty) return true;
    return name.toLowerCase().contains(needle) ||
        id.toLowerCase().contains(needle) ||
        description.toLowerCase().contains(needle) ||
        (config?.serverUrl.toLowerCase().contains(needle) ?? false);
  }

  factory ConnectorListItem.fromCatalog(
    ConnectorCatalogEntrySummary entry, {
    McpServerConfig? config,
  }) => ConnectorListItem(
    key: entry.id.trim().toLowerCase(),
    id: entry.id,
    name: entry.name,
    description: entry.description,
    source: ConnectorSource.catalog,
    category: entry.category,
    connectionState: entry.connectionState,
    installed: entry.connectionState.isInstalled,
    enabled:
        config?.enabled ??
        entry.connectionState != ConnectorConnectionState.disabled,
    catalogEntry: entry,
    config: config,
  );

  factory ConnectorListItem.fromCustom(McpServerConfig config) {
    final name = config.name.trim();
    final description = config.description?.trim().isNotEmpty == true
        ? config.description!.trim()
        : config.transport == McpTransportType.stdio
        ? (config.command?.trim() ?? '')
        : config.serverUrl.trim();
    return ConnectorListItem(
      key: config.name.trim().toLowerCase(),
      id: name,
      name: name,
      description: description,
      source: ConnectorSource.custom,
      connectionState: config.enabled
          ? ConnectorConnectionState.connected
          : ConnectorConnectionState.disabled,
      installed: true,
      enabled: config.enabled,
      config: config,
    );
  }
}

/// The ordering/filter bucket of one row, combining daemon state and local error.
ConnectorStateBucket connectorStateBucket(
  ConnectorListItem item,
  ConnectorEntryState state,
) {
  if (state.failure != null ||
      state.tools.failed ||
      state.authorizing ||
      item.connectionState == ConnectorConnectionState.authorizationRequired) {
    return ConnectorStateBucket.needsAttention;
  }
  if (item.connectionState == ConnectorConnectionState.connected) {
    return ConnectorStateBucket.connected;
  }
  return ConnectorStateBucket.notConnected;
}

/// Whether [item] is visible under [filter].
bool connectorMatchesFilter(
  ConnectorListItem item,
  ConnectorEntryState state,
  ConnectorStateFilter filter,
) => switch (filter) {
  ConnectorStateFilter.all => true,
  ConnectorStateFilter.connected =>
    connectorStateBucket(item, state) == ConnectorStateBucket.connected,
  ConnectorStateFilter.needsAttention =>
    connectorStateBucket(item, state) == ConnectorStateBucket.needsAttention,
  ConnectorStateFilter.notConnected =>
    connectorStateBucket(item, state) == ConnectorStateBucket.notConnected,
};

/// How many tools in [state] the connector enables right now.
int connectorEnabledToolCount(ConnectorListItem item, ConnectorEntryState state) {
  final disabled = state.config?.disabledTools ?? const <String>[];
  return state.tools.tools
      .where(
        (tool) =>
            item.toolSelection.includes(tool.name) &&
            !disabled.contains(tool.name),
      )
      .length;
}



/// Builds the unified list from the daemon catalog and installed configs.
///
/// Catalog entries keep the daemon order and the config backing them; every
/// installed config that is not a catalog id becomes a custom server row.
List<ConnectorListItem> buildConnectorItems({
  required List<ConnectorCatalogEntrySummary> entries,
  required Map<String, McpServerConfig> configs,
}) {
  final catalogKeys = <String>{};
  final items = <ConnectorListItem>[];
  for (final entry in entries) {
    final key = entry.id.trim().toLowerCase();
    catalogKeys.add(key);
    items.add(ConnectorListItem.fromCatalog(entry, config: configs[key]));
  }
  for (final entry in configs.entries) {
    if (catalogKeys.contains(entry.key)) continue;
    items.add(ConnectorListItem.fromCustom(entry.value));
  }
  return items;
}

/// Filters and orders rows: curated rank first, then needs attention,
/// connected, and not connected, then the daemon order.
///
/// An entry without a declared rank keeps the existing state ordering, so the
/// rank is an optional reviewed overlay and never forces a second bucket model.
List<ConnectorListItem> orderConnectorItems({
  required List<ConnectorListItem> items,
  required String query,
  required ConnectorStateFilter filter,
  required ConnectorEntryState Function(String key) stateOf,
}) {
  final visible =
      <({
        int index,
        ConnectorListItem item,
        ConnectorStateBucket bucket,
      })>[];
  for (var index = 0; index < items.length; index++) {
    final item = items[index];
    if (!item.matchesQuery(query)) continue;
    final state = stateOf(item.key);
    if (!connectorMatchesFilter(item, state, filter)) continue;
    visible.add((
      index: index,
      item: item,
      bucket: connectorStateBucket(item, state),
    ));
  }
  int compareRank(ConnectorListItem left, ConnectorListItem right) {
    final leftRank = left.rank;
    final rightRank = right.rank;
    if (leftRank == null && rightRank == null) return 0;
    if (leftRank == null) return 1;
    if (rightRank == null) return -1;
    return leftRank.compareTo(rightRank);
  }

  visible.sort((left, right) {
    final byRank = compareRank(left.item, right.item);
    if (byRank != 0) return byRank;
    final byBucket = left.bucket.index.compareTo(right.bucket.index);
    if (byBucket != 0) return byBucket;
    return left.index.compareTo(right.index);
  });
  return [for (final entry in visible) entry.item];
}

/// Whether tools should be read for this item.
///
/// A connector awaiting authorization has no session to inspect, and an
/// uninstalled catalog entry has nothing to inspect yet.
bool shouldLoadConnectorTools(ConnectorListItem item) {
  if (!item.installed) return false;
  if (item.connectionState == ConnectorConnectionState.authorizationRequired) {
    return false;
  }
  return true;
}
