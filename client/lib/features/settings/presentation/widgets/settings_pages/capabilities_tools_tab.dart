import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/data/mcp_runtime_client.dart';
import 'package:sanad_client/features/mcp/domain/models/mcp_runtime_models.dart';
import 'package:sanad_client/features/settings/data/device_settings_client.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

/// Who contributes a tool group.
enum CapabilityToolGroupKind { connector, core }

/// The core groups the Agent classifies, and the labels the Client gives them.
///
/// Membership is never declared here: the Agent derives each group from the
/// category its tools declare and reports the groups and their sizes. This enum
/// only names the ones the Client has copy for; a group the Client has no label
/// for still renders, with its id as the label.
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

/// The localized label of a core group id, falling back to the id itself so a
/// newer Agent's group is never hidden behind an empty row.
String coreToolGroupLabel(AppLocalizations l10n, String id) {
  for (final group in CapabilityCoreToolGroup.values) {
    if (group.id == id) return group.label(l10n);
  }
  return id;
}

/// One row of the Tools tab: a connector group or a core group.
@immutable
class CapabilityToolGroup {
  const CapabilityToolGroup({
    required this.id,
    required this.label,
    required this.kind,
    required this.enabled,
    this.toolCount,
    this.canWrite = false,
  });

  /// Locale-independent identity, never derived from a translated label.
  final String id;
  final String label;
  final CapabilityToolGroupKind kind;
  final bool enabled;

  /// How many tools the group contributes, when the owner reports a count.
  final int? toolCount;

  /// Whether this surface may switch the group.
  final bool canWrite;

  bool get isConnector => kind == CapabilityToolGroupKind.connector;

  @override
  bool operator ==(Object other) =>
      other is CapabilityToolGroup && other.id == id && other.enabled == enabled;

  @override
  int get hashCode => Object.hash(id, enabled);
}

/// The Tools tab: the tool groups this device supports.
///
/// Core groups come from the Agent, which derives them from the declared tool
/// category, and their switches write the workspace-scoped disabled set. A
/// connector group mirrors the enable state its connector owns; the single
/// writable control for it stays in the Connectors tab, so this surface never
/// duplicates it. Computer use keeps its one writable control — and its
/// permission state and grant action — inside its own group row.
class CapabilityToolsTab extends StatefulWidget {
  const CapabilityToolsTab({
    super.key,
    required this.device,
    required this.compact,
    this.workspaceId,
    this.workspaceName,
    this.onOpenConnectors,
  });

  final DeviceConfig device;

  /// Compact widths push the group detail instead of rendering a side pane.
  final bool compact;

  /// The workspace whose stored group set this surface reads and writes.
  ///
  /// Tool groups are workspace-scoped, so a device with no workspace open has
  /// nothing to switch; the tab then states that instead of inventing a scope.
  final String? workspaceId;

  /// Display name of [workspaceId], for the section subtitle.
  final String? workspaceName;

  /// Switches the hosting capabilities page to the Connectors tab.
  final VoidCallback? onOpenConnectors;

  @override
  State<CapabilityToolsTab> createState() => _CapabilityToolsTabState();
}

class _CapabilityToolsTabState extends State<CapabilityToolsTab>
    with AutomaticKeepAliveClientMixin {
  McpRuntimeSnapshot? _snapshot;
  bool _connectorsLoading = false;
  bool _connectorsFailed = false;

  ToolGroupSnapshot? _groups;
  bool _groupsLoading = false;
  bool _groupsFailed = false;

  DeviceSettingsSnapshot? _settings;

  String? _selectedGroupId;

  /// Tail of the write queue. Each toggle is a read-modify-write of one
  /// workspace document, so two of them are never in flight together.
  Future<void> _writeTail = Future<void>.value();
  final Set<String> _busyGroups = <String>{};
  bool _bulkRunning = false;

  @override
  bool get wantKeepAlive => true;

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
      _groups = null;
      _settings = null;
      _selectedGroupId = null;
      _startForDevice();
      return;
    }
    if (oldWidget.workspaceId != widget.workspaceId) {
      _groups = null;
      _selectedGroupId = null;
      if (widget.device.isOnline) _retry();
      return;
    }
    if (!oldWidget.device.isOnline && widget.device.isOnline) {
      // A reconnected device is an authoritative invalidation, not a rebuild:
      // the previous projection is never presented as current.
      _startForDevice();
    }
  }

  /// One read per mounted device, from the widget's own lifecycle.
  void _startForDevice() {
    _connectorsLoading = widget.device.isOnline;
    _connectorsFailed = false;
    if (!widget.device.isOnline) {
      _connectorsLoading = false;
      return;
    }
    unawaited(_fetchConnectors());
    _readGroups();
    unawaited(_readDeviceSettings());
  }

  void _retry() {
    setState(() {
      _connectorsLoading = true;
      _connectorsFailed = false;
    });
    unawaited(_fetchConnectors());
    _readGroups();
  }
  Future<void> _fetchConnectors() async {
    final client = context.read<McpRuntimeClient>();
    try {
      final snapshot = await client.listServers(
        device: widget.device,
        workspaceId: widget.workspaceId,
      );
      if (!mounted) return;
      setState(() {
        _snapshot = snapshot;
        _connectorsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _connectorsFailed = true;
        _connectorsLoading = false;
      });
    }
  }

  void _readGroups() {
    if (!widget.device.isOnline) return;
    setState(() {
      _groupsLoading = true;
      _groupsFailed = false;
    });
    unawaited(_fetchGroups());
  }

  Future<void> _fetchGroups() async {
    try {
      final snapshot = await getIt<ToolGroupsClient>().list(
        widget.device,
        workspaceId: widget.workspaceId,
      );
      if (!mounted) return;
      setState(() {
        _groups = snapshot;
        _groupsLoading = false;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _groupsFailed = true;
        _groupsLoading = false;
      });
    }
  }

  /// The device's computer-use capability and OS permission state.
  ///
  /// Read from the device settings owner rather than from agent configuration,
  /// so the group row states the access the device actually has.
  Future<void> _readDeviceSettings() async {
    try {
      final settings = await getIt<DeviceSettingsClient>().load(widget.device);
      if (!mounted) return;
      setState(() => _settings = settings);
    } catch (_) {
      // The row falls back to the switch alone; a device that does not serve
      // this block is not a reason to fail the whole tab.
    }
  }

  List<CapabilityToolGroup> _connectorGroups(AppLocalizations l10n) {
    final servers =
        _snapshot?.effective.servers ?? const <McpRuntimeServerEntry>[];
    return <CapabilityToolGroup>[
      for (final entry in servers)
        CapabilityToolGroup(
          id: 'connector:${entry.name}',
          label: entry.name,
          kind: CapabilityToolGroupKind.connector,
          enabled: entry.config.enabled,
        ),
    ];
  }

  List<CapabilityToolGroup> _coreGroups(AppLocalizations l10n) {
    final snapshot = _groups;
    if (snapshot == null) return const <CapabilityToolGroup>[];
    return <CapabilityToolGroup>[
      for (final entry in snapshot.groups)
        CapabilityToolGroup(
          id: 'core:${entry.id}',
          label: coreToolGroupLabel(l10n, entry.id),
          kind: CapabilityToolGroupKind.core,
          enabled: entry.enabled,
          toolCount: entry.toolCount,
          canWrite: snapshot.canWrite && !_bulkRunning,
        ),
    ];
  }

  /// The daemon group id behind a surface id (`core:shell` → `shell`).
  static String _daemonGroupId(CapabilityToolGroup group) =>
      group.id.startsWith('core:') ? group.id.substring(5) : group.id;

  /// The one path every switch and every bulk action takes.
  ///
  /// The row moves first and reverts to its previous value when the Agent
  /// rejects the write, so the surface reports one authority: the stored set.
  /// Writes are serialized because each one reads and rewrites one document.
  Future<bool> _writeGroup(CapabilityToolGroup group, bool enabled) async {
    final previous = !enabled;
    setState(() {
      _groups = _groups?.withGroupEnabled(_daemonGroupId(group), enabled);
      _busyGroups.add(group.id);
    });
    final written = await _serialize(() async {
      try {
        final snapshot = await getIt<ToolGroupsClient>().setGroup(
          widget.device,
          groupId: _daemonGroupId(group),
          enabled: enabled,
          workspaceId: widget.workspaceId,
        );
        if (mounted) setState(() => _groups = snapshot);
        return true;
      } catch (error) {
        if (mounted) {
          setState(
            () => _groups = _groups?.withGroupEnabled(
              _daemonGroupId(group),
              previous,
            ),
          );
          ToastUtils.showError(context, _writeFailureMessage(error));
        }
        return false;
      } finally {
        if (mounted) setState(() => _busyGroups.remove(group.id));
      }
    });
    return written;
  }

  /// Serializes one group write behind every write already queued.
  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _writeTail;
    _writeTail = completer.future.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    unawaited(previous.whenComplete(() async {
      try {
        completer.complete(await action());
      } catch (error, stackTrace) {
        completer.completeError(error, stackTrace);
      }
    }));
    return completer.future;
  }

  String _writeFailureMessage(Object error) {
    final l10n = AppLocalizations.of(context)!;
    if (error is DeviceCommandException) {
      return switch (error.code) {
        'unsupported_document' => l10n.capabilitiesToolGroupNewerAgent,
        'forbidden' => l10n.capabilitiesToolGroupOwnerRequired,
        'workspace_required' => l10n.capabilitiesToolGroupsNoWorkspace,
        'unsupported_group' => l10n.capabilitiesToolGroupUnsupported,
        _ => l10n.capabilitiesToolGroupWriteFailed,
      };
    }
    return l10n.capabilitiesToolGroupWriteFailed;
  }

  /// Enables or disables every core group through the single-toggle path.
  Future<void> _writeAllCoreGroups(List<CapabilityToolGroup> groups, bool enabled) async {
    final pending = groups.where((group) => group.enabled != enabled).toList();
    if (pending.isEmpty) return;
    setState(() => _bulkRunning = true);
    for (final group in pending) {
      await _writeGroup(group, enabled);
    }
    if (mounted) setState(() => _bulkRunning = false);
  }

  /// The one computer-use access action: grant the OS permissions the group
  /// needs, then make sure the device capability itself is on.
  Future<void> _grantComputerUseAccess() async {
    final l10n = AppLocalizations.of(context)!;
    final client = getIt<DeviceSettingsClient>();
    try {
      final granted = await client.requestComputerUsePermissions(widget.device);
      if (!mounted) return;
      if (!granted) {
        ToastUtils.showError(context, l10n.capabilitiesComputerUseAccessDenied);
        await _readDeviceSettings();
        return;
      }
      final settings = await client.update(widget.device, {
        'computer_use_enabled': true,
      });
      if (!mounted) return;
      setState(() => _settings = settings);
    } catch (error) {
      if (!mounted) return;
      ToastUtils.showError(context, _grantFailureMessage(error));
    }
  }

  String _grantFailureMessage(Object error) {
    final l10n = AppLocalizations.of(context)!;
    if (error is DeviceCommandException &&
        error.code == 'computer_use_managed_externally') {
      return l10n.capabilitiesComputerUseManagedExternally;
    }
    return l10n.capabilitiesComputerUseAccessDenied;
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
          busy: _busyGroups.contains(group.id),
          computerUse: _computerUseState,
          onToggle: (value) => _writeGroup(group, value),
          onGrantAccess: _canGrantComputerUse ? _grantComputerUseAccess : null,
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

  /// Whether the inspected device reports a grantable computer-use capability.
  bool get _canGrantComputerUse =>
      _settings != null &&
      widget.device.isOnline &&
      !(_settings?.computerUse.managedExternally ?? false);

  CapabilityComputerUseState? get _computerUseState {
    final settings = _settings;
    if (settings == null) return null;
    return CapabilityComputerUseState(
      capabilityEnabled: settings.computerUse.enabled,
      permissionsGranted: settings.computerUsePermissionsGranted,
      managedExternally: settings.computerUse.managedExternally,
    );
  }

  String? get _workspaceHint {
    final snapshot = _groups;
    if (widget.workspaceId == null || widget.workspaceId!.trim().isEmpty) {
      return 'no_workspace';
    }
    if (snapshot?.failClosed == true) return 'fail_closed';
    return null;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = AppLocalizations.of(context)!;
    final connectors = _connectorGroups(l10n);
    final core = _coreGroups(l10n);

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
    if (_connectorsLoading || _groupsLoading) {
      // A pending read states itself as one modest strip at the top of the body,
      // the same way the other Settings pages do. Stretched into the expanded
      // body the indicator would paint the whole surface instead.
      return const Align(
        alignment: Alignment.topCenter,
        child: Padding(
          padding: EdgeInsets.fromLTRB(28, 16, 28, 0),
          child: LinearProgressIndicator(),
        ),
      );
    }
    if (_connectorsFailed || _groupsFailed) {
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
                    busy: _busyGroups.contains(selected.id),
                    computerUse: selected.isConnector ? null : _computerUseState,
                    onToggle: (value) => _writeGroup(selected, value),
                    onGrantAccess:
                        !selected.isConnector && _canGrantComputerUse
                        ? _grantComputerUseAccess
                        : null,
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
    final hint = _workspaceHint;
    final scopeHint = switch (hint) {
      'no_workspace' => l10n.capabilitiesToolGroupsNoWorkspace,
      'fail_closed' => l10n.capabilitiesToolGroupNewerAgent,
      _ => l10n.capabilitiesToolGroupsWorkspace(widget.workspaceName ?? ''),
    };
    final writable = core.any((group) => group.canWrite);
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
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Text(
            scopeHint,
            key: const Key('capabilities_tool_groups_scope'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
        ),
        if (core.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              l10n.capabilitiesToolGroupsEmptyCore,
              style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
            child: Wrap(
              spacing: 8,
              children: [
                TextButton(
                  key: const Key('capabilities_tool_groups_enable_all'),
                  onPressed: writable && !_bulkRunning
                      ? () => unawaited(_writeAllCoreGroups(core, true))
                      : null,
                  child: Text(l10n.capabilitiesToolGroupsEnableAll),
                ),
                TextButton(
                  key: const Key('capabilities_tool_groups_disable_all'),
                  onPressed: writable && !_bulkRunning
                      ? () => unawaited(_writeAllCoreGroups(core, false))
                      : null,
                  child: Text(l10n.capabilitiesToolGroupsDisableAll),
                ),
              ],
            ),
          ),
        for (final group in core) _buildGroupRow(l10n, group),
      ],
    );
  }

  Widget _buildGroupRow(AppLocalizations l10n, CapabilityToolGroup group) {
    final busy = _busyGroups.contains(group.id);
    return ListTile(
      key: Key('capabilities_tool_group_${group.id}'),
      dense: true,
      selected: !widget.compact && _selectedGroupId == group.id,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Icon(
        group.isConnector
            ? Icons.extension_outlined
            : _coreGroupIcon(group.id),
        size: 20,
      ),
      title: Text(group.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        group.isConnector
            ? l10n.capabilitiesToolGroupConnector
            : group.toolCount == null
            ? l10n.capabilitiesToolGroupCore
            : l10n.capabilitiesToolGroupToolCount(group.toolCount!),
      ),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (busy)
            const Padding(
              padding: EdgeInsets.only(right: 8),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          Chip(
            label: Text(
              group.enabled
                  ? l10n.capabilitiesToolGroupEnabled
                  : l10n.capabilitiesToolGroupDisabled,
            ),
          ),
        ],
      ),
      onTap: () => _openGroup(group),
    );
  }

  static IconData _coreGroupIcon(String id) => switch (id) {
    'core:files' => Icons.folder_outlined,
    'core:shell' => Icons.terminal_outlined,
    'core:web_search' => Icons.travel_explore_outlined,
    'core:computer_use' => Icons.desktop_windows_outlined,
    _ => Icons.widgets_outlined,
  };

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

/// The device state the computer-use group row reports beside its switch.
@immutable
class CapabilityComputerUseState {
  const CapabilityComputerUseState({
    required this.capabilityEnabled,
    required this.permissionsGranted,
    required this.managedExternally,
  });

  final bool capabilityEnabled;
  final bool permissionsGranted;
  final bool managedExternally;

  /// The group can actually contribute computer-use tools on this device.
  bool get available => capabilityEnabled && permissionsGranted;
}

/// The detail surface for one tool group.
///
/// It owns the group's switch: the list row states the value and this surface
/// changes it, so one setting never has two writable controls. For computer use
/// the same surface carries the permission state and the single grant action.
class CapabilityToolGroupDetail extends StatelessWidget {
  const CapabilityToolGroupDetail({
    super.key,
    required this.group,
    required this.busy,
    required this.onToggle,
    this.computerUse,
    this.onGrantAccess,
    this.onOpenConnectors,
  });

  final CapabilityToolGroup group;
  final bool busy;

  /// Writes the group's new value and reports whether the Agent accepted it.
  final Future<bool> Function(bool enabled) onToggle;
  final CapabilityComputerUseState? computerUse;
  final Future<void> Function()? onGrantAccess;
  final VoidCallback? onOpenConnectors;

  bool get _isComputerUse => group.id == 'core:computer_use';

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final state = _isComputerUse ? computerUse : null;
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
            Chip(
              label: Text(
                group.enabled
                    ? l10n.capabilitiesToolGroupEnabled
                    : l10n.capabilitiesToolGroupDisabled,
              ),
            ),
            if (group.toolCount != null)
              Chip(label: Text(l10n.capabilitiesToolGroupToolCount(group.toolCount!))),
          ],
        ),
        if (!group.isConnector) ...[
          const SizedBox(height: 12),
          SwitchListTile(
            key: Key('capabilities_tool_group_switch_${group.id}'),
            contentPadding: EdgeInsets.zero,
            title: Text(l10n.capabilitiesToolGroupSwitchTitle),
            subtitle: Text(l10n.capabilitiesToolGroupCoreNote),
            value: group.enabled,
            onChanged: group.canWrite && !busy
                ? (value) => unawaited(onToggle(value))
                : null,
          ),
        ],
        if (state != null) ...[
          const SizedBox(height: 8),
          _ComputerUseAccess(
            state: state,
            busy: busy,
            onGrantAccess: onGrantAccess,
          ),
        ],
        const SizedBox(height: 12),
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

/// The computer-use permission state and its single grant action.
class _ComputerUseAccess extends StatelessWidget {
  const _ComputerUseAccess({
    required this.state,
    required this.busy,
    this.onGrantAccess,
  });

  final CapabilityComputerUseState state;
  final bool busy;
  final Future<void> Function()? onGrantAccess;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final granted = state.permissionsGranted;
    return Column(
      key: const Key('capabilities_computer_use_access'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              granted ? Icons.verified_user_outlined : Icons.lock_outline,
              size: 18,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                granted
                    ? l10n.capabilitiesComputerUseAccessGranted
                    : l10n.capabilitiesComputerUseAccessRequired,
              ),
            ),
          ],
        ),
        if (!state.available) ...[
          const SizedBox(height: 4),
          Text(
            state.managedExternally
                ? l10n.capabilitiesComputerUseManagedExternally
                : l10n.capabilitiesComputerUseCapabilityOff,
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
        ],
        const SizedBox(height: 8),
        FilledButton.tonalIcon(
          key: const Key('capabilities_computer_use_grant'),
          onPressed: onGrantAccess == null || busy ? null : () => unawaited(onGrantAccess!()),
          icon: const Icon(Icons.key_outlined, size: 18),
          label: Text(l10n.capabilitiesComputerUseGrantAccess),
        ),
      ],
    );
  }
}

/// Pushed detail page used by compact capabilities layouts.
///
/// It keeps the group's value locally so a switch taken here is reflected
/// without a second copy of the optimistic write: [CapabilityToolGroupDetail]
/// reports the Agent's answer through [onToggle].
class _CapabilityToolGroupDetailPage extends StatefulWidget {
  const _CapabilityToolGroupDetailPage({
    required this.group,
    required this.busy,
    required this.onToggle,
    this.computerUse,
    this.onGrantAccess,
    this.onOpenConnectors,
  });

  final CapabilityToolGroup group;
  final bool busy;
  final Future<bool> Function(bool enabled) onToggle;
  final CapabilityComputerUseState? computerUse;
  final Future<void> Function()? onGrantAccess;
  final VoidCallback? onOpenConnectors;

  @override
  State<_CapabilityToolGroupDetailPage> createState() =>
      _CapabilityToolGroupDetailPageState();
}

class _CapabilityToolGroupDetailPageState
    extends State<_CapabilityToolGroupDetailPage> {
  late bool _enabled = widget.group.enabled;
  bool _busy = false;

  @override
  void didUpdateWidget(_CapabilityToolGroupDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.group.enabled != widget.group.enabled) {
      _enabled = widget.group.enabled;
    }
  }

  Future<bool> _toggle(bool value) async {
    final previous = _enabled;
    setState(() {
      _enabled = value;
      _busy = true;
    });
    final accepted = await widget.onToggle(value);
    if (!mounted) return accepted;
    setState(() {
      _enabled = accepted ? value : previous;
      _busy = false;
    });
    return accepted;
  }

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
            group: CapabilityToolGroup(
              id: widget.group.id,
              label: widget.group.label,
              kind: widget.group.kind,
              enabled: _enabled,
              toolCount: widget.group.toolCount,
              canWrite: widget.group.canWrite,
            ),
            busy: _busy || widget.busy,
            onToggle: _toggle,
            computerUse: widget.computerUse,
            onGrantAccess: widget.onGrantAccess,
            onOpenConnectors: widget.onOpenConnectors,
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
