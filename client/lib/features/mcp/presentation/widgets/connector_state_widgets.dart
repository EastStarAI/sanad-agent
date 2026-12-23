import 'package:flutter/material.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// The localized connection-state label of one connector item.
String connectorItemStateLabel(AppLocalizations l10n, ConnectorListItem item) =>
    switch (item.connectionState) {
      ConnectorConnectionState.notConnected =>
        l10n.connectorsStateNotConnected,
      ConnectorConnectionState.connected => l10n.connectorsStateConnected,
      ConnectorConnectionState.disabled => l10n.connectorsStateDisabled,
      ConnectorConnectionState.authorizationRequired =>
        l10n.connectorsStateAuthorizationRequired,
    };

/// The localized label of one state filter.
String connectorFilterLabel(
  AppLocalizations l10n,
  ConnectorStateFilter filter,
) => switch (filter) {
  ConnectorStateFilter.all => l10n.connectorsFilterAll,
  ConnectorStateFilter.connected => l10n.connectorsStateConnected,
  ConnectorStateFilter.needsAttention => l10n.connectorsFilterNeedsAttention,
  ConnectorStateFilter.notConnected => l10n.connectorsStateNotConnected,
};

/// The state-dot color for one row.
Color connectorStateColor(
  ThemeData theme,
  ConnectorListItem item,
  ConnectorEntryState state,
) {
  final bucket = connectorStateBucket(item, state);
  if (bucket == ConnectorStateBucket.needsAttention) {
    return theme.colorScheme.error;
  }
  if (item.connectionState == ConnectorConnectionState.connected) {
    return theme.colorScheme.primary;
  }
  return theme.colorScheme.outline;
}

/// A compact source badge: Catalog or Custom.
class ConnectorSourceBadge extends StatelessWidget {
  const ConnectorSourceBadge({super.key, required this.source});

  final ConnectorSource source;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final label = source == ConnectorSource.catalog
        ? l10n.connectorsSourceCatalog
        : l10n.connectorsSourceCustom;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        label,
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

/// A state dot beside its localized label.
class ConnectorStateIndicator extends StatelessWidget {
  const ConnectorStateIndicator({
    super.key,
    required this.label,
    required this.color,
  });

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ],
    );
  }
}
