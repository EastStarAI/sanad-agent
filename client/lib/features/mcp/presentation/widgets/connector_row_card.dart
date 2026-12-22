import 'package:flutter/material.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_state_widgets.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

enum _ConnectorRowAction { showTools, signOut, remove }

/// Width below which card controls move under the identity instead of beside
/// it, so a narrow column never overflows.
const double _inlineControlsMinWidth = 380;

/// One compact connector card: identity, one-line description, and only the
/// state or action that needs attention.
///
/// The card is the same in the wide two-column grid and the narrow list, so it
/// never assumes the width of its column. Tapping the identity opens the detail
/// dialog; every inline control stays a sibling of that tap target.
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
    final bucket = connectorStateBucket(item, state);
    final showConnect =
        item.source == ConnectorSource.catalog &&
        (item.connectionState == ConnectorConnectionState.notConnected ||
            item.connectionState ==
                ConnectorConnectionState.authorizationRequired ||
            state.failure != null);
    final busy = state.connecting || state.authorizing;
    final connectLabel = busy
        ? l10n.connectorsConnecting
        : item.connectionState == ConnectorConnectionState.notConnected
        ? l10n.connectorsConnect
        : l10n.connectorsReconnect;
    final canShowTools = item.installed;
    final canSignOut =
        item.source == ConnectorSource.catalog &&
        item.catalogEntry?.authorization.needsBrowserConsent == true &&
        item.installed;
    final canRemove = item.installed && item.config != null;
    final hasMenu = canShowTools || canSignOut || canRemove;
    final showStatusDot =
        bucket == ConnectorStateBucket.needsAttention ||
        item.connectionState == ConnectorConnectionState.connected;
    final actions = <Widget>[
      if (showConnect)
        _ConnectAction(
          item: item,
          busy: busy,
          label: connectLabel,
          onConnect: onConnect,
        ),
      if (item.installed)
        MergeSemantics(
          child: Semantics(
            label: item.enabled
                ? l10n.mcpDisableNamed(item.name)
                : l10n.mcpEnableNamed(item.name),
            // The switch keeps its own toggled/enabled state and tap action: an
            // excluded child left a label-only node a screen reader could not
            // activate or read as on/off.
            child: SizedBox(
              height: 44,
              child: Transform.scale(
                // Only the paint shrinks to a compact mark; the 44px box stays
                // the pointer and semantics target.
                scale: 0.58,
                transformHitTests: false,
                child: Switch(
                  key: Key('connectors_enabled_${item.id}'),
                  value: item.enabled,
                  onChanged: item.config == null ? null : onToggleEnabled,
                ),
              ),
            ),
          ),
        ),
      if (hasMenu)
        _OverflowMenu(
          item: item,
          canShowTools: canShowTools,
          canSignOut: canSignOut,
          canRemove: canRemove,
          onShowTools: onShowTools,
          onRevoke: onRevoke,
          onRemove: onRemove,
        ),
    ];
    final identity = Row(
      children: [
        ConnectorBrandIcon(
          connectorId: item.catalogEntry?.id ?? item.id,
          name: item.name,
          declaredIcon: item.catalogEntry?.declaredIcon,
          size: 32,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                item.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (item.description.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  item.description,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ],
          ),
        ),
        if (showStatusDot)
          Tooltip(
            message: stateLabel,
            child: Container(
              key: Key('connectors_state_${item.id}'),
              width: 8,
              height: 8,
              margin: const EdgeInsets.symmetric(horizontal: 8),
              decoration: BoxDecoration(
                color: connectorStateColor(theme, item, state),
                shape: BoxShape.circle,
              ),
            ),
          ),
      ],
    );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: l10n.connectorCardSemantics(item.name, stateLabel),
      child: Material(
        color: theme.colorScheme.surface,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(
            color: theme.colorScheme.outline.withValues(alpha: 0.14),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final inlineControls =
                constraints.maxWidth >= _inlineControlsMinWidth;
            final tapTarget = InkWell(
              key: Key('connectors_entry_${item.id}'),
              onTap: onOpenDetail,
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  12,
                  12,
                  inlineControls ? 4 : 12,
                  inlineControls ? 12 : 8,
                ),
                child: identity,
              ),
            );
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (inlineControls)
                  Padding(
                    padding: const EdgeInsetsDirectional.only(end: 2),
                    child: Row(
                      children: [
                        Expanded(child: tapTarget),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: actions,
                        ),
                      ],
                    ),
                  )
                else ...[
                  tapTarget,
                  if (actions.isNotEmpty)
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        12,
                        0,
                        8,
                        10,
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: actions,
                      ),
                    ),
                ],
                if (state.authorizing)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(12, 0, 8, 10),
                    child: Row(
                      key: Key('connectors_authorizing_${item.id}'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(
                          width: 14,
                          height: 14,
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
                    padding: const EdgeInsets.fromLTRB(12, 0, 8, 8),
                    child: Row(
                      key: Key('connectors_error_${item.id}'),
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          Icons.error_outline,
                          size: 16,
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
            );
          },
        ),
      ),
    );
  }
}

/// The compact primary action: a small icon-only connect, reconnect, or a
/// spinner while in flight.
///
/// It follows the calm directory row: the label lives in the tooltip and
/// semantics, not in a filled CTA painted on every card.
class _ConnectAction extends StatelessWidget {
  const _ConnectAction({
    required this.item,
    required this.busy,
    required this.label,
    required this.onConnect,
  });

  final ConnectorListItem item;
  final bool busy;
  final String label;
  final VoidCallback onConnect;

  @override
  Widget build(BuildContext context) {
    final notConnected =
        item.connectionState == ConnectorConnectionState.notConnected;
    return IconButton(
      key: Key('connectors_connect_${item.id}'),
      tooltip: label,
      onPressed: busy ? null : onConnect,
      iconSize: 18,
      style: IconButton.styleFrom(
        // The glyph stays 18px; the button box is the 44px touch target.
        minimumSize: const Size(44, 44),
        maximumSize: const Size(44, 44),
        padding: EdgeInsets.zero,
      ),
      icon: busy
          ? const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : Icon(notConnected ? Icons.add : Icons.refresh),
    );
  }
}

class _OverflowMenu extends StatelessWidget {
  const _OverflowMenu({
    required this.item,
    required this.canShowTools,
    required this.canSignOut,
    required this.canRemove,
    required this.onShowTools,
    required this.onRevoke,
    required this.onRemove,
  });

  final ConnectorListItem item;
  final bool canShowTools;
  final bool canSignOut;
  final bool canRemove;
  final VoidCallback onShowTools;
  final VoidCallback onRevoke;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return PopupMenuButton<_ConnectorRowAction>(
      key: Key('connectors_overflow_${item.id}'),
      tooltip: l10n.connectorsMoreActions,
      icon: const Icon(Icons.more_horiz, size: 20),
      onSelected: (action) => switch (action) {
        _ConnectorRowAction.showTools => onShowTools(),
        _ConnectorRowAction.signOut => onRevoke(),
        _ConnectorRowAction.remove => onRemove(),
      },
      itemBuilder: (context) => [
        if (canShowTools)
          PopupMenuItem(
            key: Key('connectors_menu_show_tools_${item.id}'),
            value: _ConnectorRowAction.showTools,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: const Icon(Icons.visibility_outlined, size: 18),
              title: Text(l10n.connectorsShowTools),
            ),
          ),
        if (canSignOut)
          PopupMenuItem(
            key: Key('connectors_menu_sign_out_${item.id}'),
            value: _ConnectorRowAction.signOut,
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: const Icon(Icons.link_off, size: 18),
              title: Text(l10n.connectorsSignOut),
            ),
          ),
        if (canRemove)
          PopupMenuItem(
            key: Key('connectors_menu_remove_${item.id}'),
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
                style: TextStyle(color: theme.colorScheme.error),
              ),
            ),
          ),
      ],
    );
  }
}
