import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart';

import 'package:sanad_client/features/mcp/domain/models/connector_catalog_models.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_authorization_section.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_brand_icon.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_entry_state.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_list_item.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_state_widgets.dart';
import 'package:sanad_client/features/mcp/presentation/widgets/connector_tool_panel.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/glass_backdrop_filter.dart';

/// Everything the detail surface renders for one connector at one revision.
class ConnectorDetailData {
  const ConnectorDetailData({required this.item, required this.state});

  final ConnectorListItem item;
  final ConnectorEntryState state;
}

/// The dedicated connector detail surface: overview, authorization, settings,
/// and tools in one scrollable dialog.
///
/// Settings stays above Tools so configuration and sign-out controls are
/// reachable without scrolling past a long tool list; Tools bounds its own list
/// in a separately scrollable area.
///
/// The host owns the daemon data and every mutation; this dialog reads the
/// current snapshot through [read] on each [revision] and reports intent through
/// typed callbacks.
class ConnectorDetailDialog extends StatefulWidget {
  const ConnectorDetailDialog({
    super.key,
    required this.entryId,
    required this.read,
    required this.revision,
    required this.onConnect,
    required this.onReauthorize,
    required this.onRevoke,
    required this.onRetryConnect,
    required this.onCancelAuthorization,
    required this.onToggleEnabled,
    required this.onToggleTool,
    required this.onRetryTools,
    required this.onRemove,
    this.onEditCustom,
    this.focusTools = false,
  });

  final String entryId;
  final ConnectorDetailData? Function() read;
  final ValueListenable<int> revision;
  final bool focusTools;
  final VoidCallback onConnect;
  final VoidCallback onReauthorize;
  final Future<bool> Function() onRevoke;
  final VoidCallback onRetryConnect;
  final VoidCallback onCancelAuthorization;
  final ValueChanged<bool> onToggleEnabled;
  final void Function(String toolName, bool enabled) onToggleTool;
  final VoidCallback onRetryTools;
  final Future<bool> Function() onRemove;
  final VoidCallback? onEditCustom;

  @override
  State<ConnectorDetailDialog> createState() => _ConnectorDetailDialogState();
}

class _ConnectorDetailDialogState extends State<ConnectorDetailDialog> {
  final GlobalKey _toolsAnchorKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    if (widget.focusTools) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        final context = _toolsAnchorKey.currentContext;
        if (context != null) {
          Scrollable.ensureVisible(context, duration: Duration.zero);
        }
      });
    }
  }

  Future<void> _revokeAndClose() async {
    final removed = await widget.onRevoke();
    if (removed && mounted) Navigator.of(context).pop();
  }

  Future<void> _removeAndClose() async {
    final removed = await widget.onRemove();
    if (removed && mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    return Dialog(
      key: Key('connectors_detail_dialog_${widget.entryId}'),
      // The shared glass window surface: its blur keeps the page behind
      // unreadable, like every other glass dialog.
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
      child: GlassDialogSurface(
        borderRadius: BorderRadius.circular(16),
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: 640,
            maxHeight: MediaQuery.sizeOf(context).height * 0.86,
          ),
          child: ValueListenableBuilder<int>(
            valueListenable: widget.revision,
            builder: (context, _, _) {
              final data = widget.read();
              if (data == null) {
                return const SizedBox(width: 420, height: 120);
              }
              final l10n = AppLocalizations.of(context)!;
              return Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 12),
                    child: Row(
                      children: [
                        ConnectorBrandIcon(
                          connectorId: data.item.catalogEntry?.id ?? data.item.id,
                          name: data.item.name,
                          declaredIcon: data.item.catalogEntry?.declaredIcon,
                          size: 40,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            data.item.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                          ),
                        ),
                        IconButton(
                          key: const Key('connectors_detail_close'),
                          tooltip: l10n.close,
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                  ),
                  Divider(
                    height: 1,
                    color: Theme.of(
                      context,
                    ).colorScheme.outline.withValues(alpha: 0.12),
                  ),
                  Flexible(
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _DetailSection(
                            key: const Key('connectors_detail_section_overview'),
                            title: l10n.connectorsDetailOverview,
                            child: _overview(context, l10n, data),
                          ),
                          const SizedBox(height: 20),
                          _DetailSection(
                            key: const Key(
                              'connectors_detail_section_authorization',
                            ),
                            title: l10n.connectorsDetailAuthorization,
                            child: _authorization(context, l10n, data),
                          ),
                          const SizedBox(height: 20),
                          _DetailSection(
                            key: const Key('connectors_detail_section_settings'),
                            title: l10n.connectorsDetailSettings,
                            child: _settings(context, l10n, data),
                          ),
                          const SizedBox(height: 20),
                          _DetailSection(
                            key: const Key('connectors_detail_section_tools'),
                            title: l10n.connectorsDetailTools,
                            child: Container(
                              key: _toolsAnchorKey,
                              child: _tools(context, l10n, data),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _overview(
    BuildContext context,
    AppLocalizations l10n,
    ConnectorDetailData data,
  ) {
    final item = data.item;
    final state = data.state;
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
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 6,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConnectorSourceBadge(
              key: Key('connectors_detail_source_${item.id}'),
              source: item.source,
            ),
            ConnectorStateIndicator(
              key: Key('connectors_detail_state_${item.id}'),
              label: stateLabel,
              color: stateColor,
            ),
          ],
        ),
        if (item.description.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(item.description, style: theme.textTheme.bodyMedium),
        ],
        if (showConnect) ...[
          const SizedBox(height: 12),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.tonal(
              key: Key('connectors_detail_connect_${item.id}'),
              onPressed: busy ? null : widget.onConnect,
              child: Text(connectLabel),
            ),
          ),
        ],
        if (state.authorizing) ...[
          const SizedBox(height: 12),
          Row(
            key: Key('connectors_detail_authorizing_${item.id}'),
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
                key: Key('connectors_detail_cancel_auth_${item.id}'),
                onPressed: widget.onCancelAuthorization,
                child: Text(l10n.connectorsCancelAuthorization),
              ),
            ],
          ),
        ],
        if (state.failure != null) ...[
          const SizedBox(height: 12),
          Row(
            key: Key('connectors_detail_error_${item.id}'),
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
                key: Key('connectors_detail_retry_${item.id}'),
                onPressed: state.connecting ? null : widget.onRetryConnect,
                child: Text(l10n.retry),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _authorization(
    BuildContext context,
    AppLocalizations l10n,
    ConnectorDetailData data,
  ) {
    final item = data.item;
    final state = data.state;
    final theme = Theme.of(context);
    if (item.isCustom) {
      return Text(
        l10n.connectorsCustomServerAuthNote,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    final entry = item.catalogEntry!;
    final children = <Widget>[];
    if (entry.displayedScopes.values.isNotEmpty) {
      children.add(ConnectorScopesView(entry: entry));
    }
    final setupNote = entry.setupNote?.trim();
    if (setupNote != null && setupNote.isNotEmpty) {
      children.add(
        Padding(
          key: Key('connectors_setup_note_${item.id}'),
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.connectorsSetupNote,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 2),
              Text(
                setupNote,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (entry.redirect != null) {
      children.add(ConnectorRedirectNote(entry: entry));
    }
    if (entry.connectionState == ConnectorConnectionState.connected && entry.postConnect?.trim().isNotEmpty == true) {
      children.add(
        Padding(
          key: Key('connectors_post_connect_${item.id}'),
          padding: const EdgeInsets.only(top: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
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
            ],
          ),
        ),
      );
    }
    if (entry.authorization.needsBrowserConsent) {
      if (item.installed) {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: ConnectorAuthorizationActions(
              entry: entry,
              busy: state.connecting || state.authorizing,
              onReauthorize: widget.onReauthorize,
              onRevoke: () => unawaited(_revokeAndClose()),
            ),
          ),
        );
      } else {
        children.add(
          Padding(
            padding: const EdgeInsets.only(top: 10),
            child: Text(
              l10n.connectorsAuthorizationNeeded,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        );
      }
    } else {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Text(
            l10n.connectorsNoAuthRequired,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ),
      );
    }
    if (children.isEmpty) {
      children.add(
        Text(
          l10n.connectorsNoAuthRequired,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }

  Widget _tools(
    BuildContext context,
    AppLocalizations l10n,
    ConnectorDetailData data,
  ) {
    final item = data.item;
    final state = data.state;
    final theme = Theme.of(context);
    if (!item.installed) {
      return Text(
        l10n.connectorsToolsConnectFirst,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    if (item.connectionState == ConnectorConnectionState.authorizationRequired) {
      return Text(
        l10n.connectorsToolsSignInRequired,
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return ConnectorToolPanel(
      entryId: item.id,
      connectorName: item.name,
      selection: item.toolSelection,
      tools: state.tools.tools,
      disabledTools: item.config?.disabledTools.toSet() ?? const <String>{},
      loading: state.tools.loading,
      failed: state.tools.failed,
      writesEnabled: item.enabled && item.config != null,
      onRetry: widget.onRetryTools,
      onToggleTool: widget.onToggleTool,
    );
  }

  Widget _settings(
    BuildContext context,
    AppLocalizations l10n,
    ConnectorDetailData data,
  ) {
    final item = data.item;
    final theme = Theme.of(context);
    final children = <Widget>[];
    if (item.config != null) {
      children.add(
        Row(
          children: [
            MergeSemantics(
              child: Semantics(
                label: l10n.mcpToggleServerSemantics(
                  item.enabled ? l10n.mcpDisable : l10n.mcpEnable,
                  item.name,
                ),
                // The Switch keeps its own toggled/enabled state and tap
                // action; excluding its semantics left a label-only node.
                child: Switch(
                  key: Key('connectors_detail_enabled_${item.id}'),
                  value: item.enabled,
                  onChanged: widget.onToggleEnabled,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              item.enabled ? l10n.mcpEnabled : l10n.mcpDisabled,
              style: theme.textTheme.bodySmall,
            ),
          ],
        ),
      );
    }
    if (item.isCustom && widget.onEditCustom != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: OutlinedButton.icon(
              key: Key('connectors_detail_edit_${item.id}'),
              onPressed: widget.onEditCustom,
              icon: const Icon(Icons.edit_outlined, size: 18),
              label: Text(l10n.connectorsEditServer),
            ),
          ),
        ),
      );
    }
    if (item.source == ConnectorSource.catalog &&
        item.catalogEntry?.authorization.needsBrowserConsent == true &&
        item.installed) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              TextButton.icon(
                key: Key('connectors_detail_sign_out_${item.id}'),
                onPressed: () => unawaited(_revokeAndClose()),
                icon: const Icon(Icons.link_off, size: 18),
                label: Text(l10n.connectorsSignOut),
              ),
              Text(
                l10n.connectorsSignOutHint,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (item.installed && item.config != null) {
      children.add(
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: Key('connectors_remove_${item.id}'),
              onPressed: () => unawaited(_removeAndClose()),
              icon: const Icon(Icons.delete_outline, size: 18),
              label: Text(l10n.connectorsRemoveServer),
              style: TextButton.styleFrom(
                foregroundColor: theme.colorScheme.error,
              ),
            ),
          ),
        ),
      );
    }
    if (children.isEmpty) {
      children.add(
        Text(
          l10n.connectorsSettingsUnavailable,
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    );
  }
}

class _DetailSection extends StatelessWidget {
  const _DetailSection({
    super.key,
    required this.title,
    required this.child,
  });

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(height: 8),
        child,
      ],
    );
  }
}
