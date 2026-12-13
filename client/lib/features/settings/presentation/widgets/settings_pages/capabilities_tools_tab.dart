import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Who contributes a tool group.
enum CapabilityToolGroupKind { connector, core }

/// The core tool groups the Client can name today.
///
/// Task 546f replaces this declared list with groups derived from each tool's
/// declared category in the daemon catalog and adds their switches. Until that
/// lands every core group is rendered view-only, so this list is presentation
/// data only and never claims a disabled state.
enum CapabilityCoreToolGroup {
  files('files'),
  shell('shell'),
  webSearch('web_search'),
  computerUse('computer_use');

  const CapabilityCoreToolGroup(this.id);

  /// Stable, locale-independent identity used by keys and automation.
  final String id;

  String label(AppLocalizations l10n) => switch (this) {
    CapabilityCoreToolGroup.files => l10n.capabilitiesCoreGroupFiles,
    CapabilityCoreToolGroup.shell => l10n.capabilitiesCoreGroupShell,
    CapabilityCoreToolGroup.webSearch => l10n.capabilitiesCoreGroupWebSearch,
    CapabilityCoreToolGroup.computerUse => l10n.capabilitiesCoreGroupComputerUse,
  };
}

/// One row of the Tools tab: a connector group or a core group.
@immutable
class CapabilityToolGroup {
  const CapabilityToolGroup({
    required this.id,
    required this.label,
    required this.kind,
    required this.enabled,
  });

  /// Locale-independent identity, never derived from a translated label.
  final String id;
  final String label;
  final CapabilityToolGroupKind kind;
  final bool enabled;

  bool get isConnector => kind == CapabilityToolGroupKind.connector;

  @override
  bool operator ==(Object other) => other is CapabilityToolGroup && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// The Tools tab: the tool groups this device already supports.
///
/// A connector group mirrors the enable state its connector owns; the single
/// writable control for it stays in the Connectors tab, so this surface never
/// duplicates it. Core groups have no writable control yet and are marked
/// view-only until task 546f.
class CapabilityToolsTab extends StatefulWidget {
  const CapabilityToolsTab({
    super.key,
    required this.device,
    required this.compact,
    this.onOpenConnectors,
  });

  final DeviceConfig device;

  /// Compact widths push the group detail instead of rendering a side pane.
  final bool compact;

  /// Switches the hosting capabilities page to the Connectors tab.
  final VoidCallback? onOpenConnectors;

  @override
  State<CapabilityToolsTab> createState() => _CapabilityToolsTabState();
}

class _CapabilityToolsTabState extends State<CapabilityToolsTab> {
  McpRuntimeSnapshot? _snapshot;
  bool _loading = false;
  bool _failed = false;
  String? _selectedGroupId;

  @override
  void initState() {
    super.initState();
    _startForDevice();
  }

  @override
  void didUpdateWidget(CapabilityToolsTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id) {
      _snapshot = null;
      _selectedGroupId = null;
      _startForDevice();
      return;
    }
    if (!oldWidget.device.isOnline && widget.device.isOnline) {
      // A reconnected device is an authoritative invalidation, not a rebuild:
      // the previous projection is never presented as current.
      _loading = true;
      _failed = false;
      unawaited(_fetch());
    }
  }

  /// One read per mounted device, from the widget's own lifecycle.
  void _startForDevice() {
    _loading = widget.device.isOnline;
    _failed = false;
    if (_loading) unawaited(_fetch());
  }

  void _retry() {
    setState(() {
      _loading = true;
      _failed = false;
    });
    unawaited(_fetch());
  }

  Future<void> _fetch() async {
    final client = context.read<McpRuntimeClient>();
    try {
      final snapshot = await client.listServers(device: widget.device);
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _loading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _failed = true;
        _loading = false;
      });
    }
  }

  List<CapabilityToolGroup> _groups(AppLocalizations l10n) {
    final servers = _snapshot?.effective.servers ?? const <McpRuntimeServerEntry>[];
    return <CapabilityToolGroup>[
      for (final entry in servers)
        CapabilityToolGroup(
          id: 'connector:${entry.name}',
          label: entry.name,
          kind: CapabilityToolGroupKind.connector,
          enabled: entry.config.enabled,
        ),
      for (final core in CapabilityCoreToolGroup.values)
        CapabilityToolGroup(
          id: 'core:${core.id}',
          label: core.label(l10n),
          kind: CapabilityToolGroupKind.core,
          enabled: true,
        ),
    ];
  }

  void _openGroup(CapabilityToolGroup group) {
    if (!widget.compact) {
      setState(() => _selectedGroupId = group.id);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (routeContext) => _CapabilityToolGroupDetailPage(
          group: group,
          onOpenConnectors: widget.onOpenConnectors == null
              ? null
              : () {
                  Navigator.of(routeContext).pop();
                  widget.onOpenConnectors!();
                },
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final groups = _groups(l10n);
    final connectors = groups.where((group) => group.isConnector).toList(growable: false);
    final core = groups.where((group) => !group.isConnector).toList(growable: false);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(28, 20, 28, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                l10n.capabilitiesTabTools,
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.capabilitiesToolsSubtitle(widget.device.name),
                style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
              ),
            ],
          ),
        ),
        Expanded(child: _buildBody(context, l10n, connectors, core)),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    List<CapabilityToolGroup> connectors,
    List<CapabilityToolGroup> core,
  ) {
    if (!widget.device.isOnline) {
      return _message(context, l10n.capabilitiesToolsOffline);
    }
    if (_loading) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: 28),
        child: LinearProgressIndicator(),
      );
    }
    if (_failed) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(l10n.capabilitiesToolGroupsFailed),
            const SizedBox(height: 12),
            OutlinedButton(
              key: const Key('capabilities_tool_groups_retry'),
              onPressed: _retry,
              child: Text(l10n.retry),
            ),
          ],
        ),
      );
    }

    final list = _buildGroupList(context, l10n, connectors, core);
    if (widget.compact) return list;

    final selected = _selectedGroupId == null
        ? null
        : [...connectors, ...core].where((group) => group.id == _selectedGroupId).firstOrNull;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(flex: 3, child: list),
        const VerticalDivider(width: 1),
        Expanded(
          flex: 2,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
            child: selected == null
                ? Text(
                    l10n.capabilitiesToolGroupSelectHint,
                    style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                  )
                : CapabilityToolGroupDetail(
                    group: selected,
                    onOpenConnectors: widget.onOpenConnectors,
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildGroupList(
    BuildContext context,
    AppLocalizations l10n,
    List<CapabilityToolGroup> connectors,
    List<CapabilityToolGroup> core,
  ) {
    return ListView(
      key: const Key('capabilities_tool_groups'),
      padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
      children: [
        _SectionLabel(l10n.capabilitiesToolGroupsConnectors),
        if (connectors.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              l10n.capabilitiesToolGroupsEmptyConnectors,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          ),
        for (final group in connectors) _buildGroupRow(l10n, group),
        _SectionLabel(l10n.capabilitiesToolGroupsCore),
        for (final group in core) _buildGroupRow(l10n, group),
      ],
    );
  }

  Widget _buildGroupRow(AppLocalizations l10n, CapabilityToolGroup group) {
    return ListTile(
      key: Key('capabilities_tool_group_${group.id}'),
      dense: true,
      selected: !widget.compact && _selectedGroupId == group.id,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Icon(
        group.isConnector ? Icons.extension_outlined : Icons.widgets_outlined,
        size: 20,
      ),
      title: Text(group.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        group.isConnector ? l10n.capabilitiesToolGroupConnector : l10n.capabilitiesToolGroupCore,
      ),
      trailing: Chip(
        label: Text(
          group.isConnector
              ? (group.enabled ? l10n.capabilitiesToolGroupEnabled : l10n.capabilitiesToolGroupDisabled)
              : l10n.capabilitiesToolGroupViewOnly,
        ),
      ),
      onTap: () => _openGroup(group),
    );
  }

  Widget _message(BuildContext context, String message) => Center(
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Text(
        message,
        textAlign: TextAlign.center,
        style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
      ),
    ),
  );
}

/// The detail surface for one tool group.
///
/// Wide layouts render it in a side pane; compact layouts push it as a page.
class CapabilityToolGroupDetail extends StatelessWidget {
  const CapabilityToolGroupDetail({super.key, required this.group, this.onOpenConnectors});

  final CapabilityToolGroup group;
  final VoidCallback? onOpenConnectors;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    return Column(
      key: const Key('capabilities_tool_group_detail'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          group.label,
          style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Chip(
              label: Text(
                group.isConnector ? l10n.capabilitiesToolGroupConnector : l10n.capabilitiesToolGroupCore,
              ),
            ),
            if (group.isConnector)
              Chip(
                label: Text(
                  group.enabled
                      ? l10n.capabilitiesToolGroupEnabled
                      : l10n.capabilitiesToolGroupDisabled,
                ),
              )
            else
              Chip(
                key: const Key('capabilities_tool_group_view_only'),
                label: Text(l10n.capabilitiesToolGroupViewOnly),
              ),
          ],
        ),
        const SizedBox(height: 16),
        Text(
          group.isConnector
              ? l10n.capabilitiesToolGroupConnectorNote
              : l10n.capabilitiesToolGroupCoreNote,
          style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
        ),
        if (group.isConnector && onOpenConnectors != null) ...[
          const SizedBox(height: 16),
          FilledButton.tonalIcon(
            key: const Key('capabilities_open_connectors_btn'),
            onPressed: onOpenConnectors,
            icon: const Icon(Icons.extension_outlined, size: 18),
            label: Text(l10n.capabilitiesOpenConnectors),
          ),
        ],
      ],
    );
  }
}

/// Pushed detail page used by compact capabilities layouts.
class _CapabilityToolGroupDetailPage extends StatelessWidget {
  const _CapabilityToolGroupDetailPage({required this.group, this.onOpenConnectors});

  final CapabilityToolGroup group;
  final VoidCallback? onOpenConnectors;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        title: Text(l10n.capabilitiesToolGroupDetails),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
          child: CapabilityToolGroupDetail(
            group: group,
            onOpenConnectors: onOpenConnectors,
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 16, 12, 6),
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
