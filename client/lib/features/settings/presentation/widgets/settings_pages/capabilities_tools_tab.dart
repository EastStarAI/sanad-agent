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

import 'capability_tool_group_detail.dart';
import 'capability_tool_group_models.dart';

/// Why a workspace-scoped Tools tab cannot switch a group, if it cannot.
///
/// The hint is a closed set rather than free text: each case owns exactly one
/// localized sentence, and no case can invent a new English literal.
enum _ToolGroupScopeHint {
  /// Nothing blocks switching; the scope subtitle explains the surface.
  none,

  /// The surface is workspace-scoped but no workspace is selected.
  noWorkspace,

  /// The effective policy is fail-closed for this workspace.
  failClosed,

  /// The device baseline itself is fail-closed.
  globalFailClosed,
}

/// The Tools tab: every agent tool group plus the connectors, in one scope.
///
/// Device-level Capabilities edits the global baseline ([scope] global); the
/// workspace Capabilities tab reads the effective state and writes only the
/// workspace narrowing ([scope] workspace). A group the baseline switched off is
/// reported locked in a workspace instead of offering an override, because a
/// workspace can only take capability away.
///
/// Connector rows mirror the state their connector owns; the writable control
/// for a connector's own enablement stays in the Connectors tab. What this
/// surface adds for a connector is the workspace narrowing, which never touches
/// connector configuration, credentials, or OAuth.
class CapabilityToolsTab extends StatefulWidget {
  const CapabilityToolsTab({
    super.key,
    required this.device,
    required this.compact,
    this.workspaceId,
    this.workspaceName,
    this.scope = ToolControlScope.workspace,
    this.onOpenConnectors,
  });

  final DeviceConfig device;

  /// Compact widths push the group detail instead of rendering a side pane.
  final bool compact;

  /// The workspace whose narrowing this surface reads and writes.
  ///
  /// A workspace-scoped surface with no workspace has nothing to switch; the
  /// tab states that instead of inventing a scope. In global scope it is only
  /// listing context for workspace-installed skills.
  final String? workspaceId;

  /// Display name of [workspaceId], for the section subtitle.
  final String? workspaceName;

  /// Whether this surface writes the baseline or one workspace's narrowing.
  final ToolControlScope scope;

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

  /// Connectors whose tool inspection failed, keyed by connector row id
  /// (`connector:<name>`) so a same-named agent group never shares an error.
  /// One bounded flag per connector: its previously known tools stay on screen,
  /// writes stay disabled, and the missing part is explained. Cleared when the
  /// scope changes.
  final Set<String> _connectorToolErrors = <String>{};

  DeviceSettingsSnapshot? _settings;

  String? _selectedRowId;

  /// Tail of the write queue. Each toggle is a read-modify-write of one
  /// document, so two of them are never in flight together.
  Future<void> _writeTail = Future<void>.value();
  final Set<String> _busyRows = <String>{};
  bool _bulkRunning = false;

  bool get _workspaceScope => widget.scope == ToolControlScope.workspace;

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
      _selectedRowId = null;
      _connectorToolErrors.clear();
      _startForDevice();
      return;
    }
    if (oldWidget.workspaceId != widget.workspaceId ||
        oldWidget.scope != widget.scope) {
      _groups = null;
      _selectedRowId = null;
      _connectorToolErrors.clear();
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
        scope: widget.scope,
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

  List<CapabilityToolRow> _connectorRows(AppLocalizations l10n) {
    final servers =
        _snapshot?.effective.servers ?? const <McpRuntimeServerEntry>[];
    return <CapabilityToolRow>[
      for (final entry in servers)
        ?_connectorRowFor(entry.name, ownerEnabled: entry.config.enabled),
    ];
  }

  /// One connector row, merging its inventory entry with the tool-control
  /// projection. Null when the connector is no longer in the inventory.
  CapabilityToolRow? _connectorRowFor(
    String name, {
    bool? ownerEnabled,
  }) {
    final servers =
        _snapshot?.effective.servers ?? const <McpRuntimeServerEntry>[];
    final entry = servers.where((server) => server.name == name).firstOrNull;
    if (entry == null && ownerEnabled == null) return null;
    return CapabilityToolRow.fromConnector(
      name: name,
      ownerEnabled: ownerEnabled ?? entry?.config.enabled ?? true,
      control: _groups?.connectorFor(name),
      canWrite: (_groups?.canWrite ?? false) && !_bulkRunning,
      workspaceScope: _workspaceScope,
    );
  }

  List<CapabilityToolRow> _agentRows(AppLocalizations l10n) {
    final snapshot = _groups;
    if (snapshot == null) return const <CapabilityToolRow>[];
    return <CapabilityToolRow>[
      for (final entry in snapshot.groups)
        // An empty group has no tool to control, so it is not a row. `other`
        // appears only when an unclassified tool gives it a member.
        if (entry.toolCount > 0)
          CapabilityToolRow.fromGroup(
            entry,
            l10n: l10n,
            canWrite: snapshot.canWrite && !_bulkRunning,
            workspaceScope: _workspaceScope,
          ),
    ];
  }

  /// The one path every switch and every bulk action takes.
  ///
  /// The row moves first and reverts to the previous projection when the Agent
  /// rejects the write, so the surface reports one authority: the stored
  /// documents. Writes are serialized because each one reads and rewrites one
  /// document.
  Future<bool> _write({
    required CapabilityToolRow row,
    required bool enabled,
    String? toolId,
    String? skillId,
    String? connectorId,
    ToolGroupSnapshot? Function(ToolGroupSnapshot current)? optimistic,
  }) async {
    final previous = _groups;
    setState(() {
      if (optimistic != null && _groups != null) {
        _groups = optimistic(_groups!);
      }
      _busyRows.add(row.id);
    });
    final written = await _serialize(() async {
      try {
        final snapshot = await getIt<ToolGroupsClient>().setGroup(
          widget.device,
          groupId: row.isConnector ? 'connector:${row.daemonId}' : row.daemonId,
          enabled: enabled,
          workspaceId: widget.workspaceId,
          scope: widget.scope,
          toolId: toolId,
          skillId: skillId,
          connectorId: connectorId,
        );
        if (mounted) setState(() => _groups = snapshot);
        return true;
      } catch (error) {
        if (mounted) {
          setState(() => _groups = previous);
          ToastUtils.showError(context, _writeFailureMessage(error));
        }
        return false;
      } finally {
        if (mounted) setState(() => _busyRows.remove(row.id));
      }
    });
    return written;
  }

  Future<bool> _writeGroup(CapabilityToolRow row, bool enabled) => _write(
    row: row,
    enabled: enabled,
    optimistic: (current) => current.withGroupEnabled(row.daemonId, enabled),
  );

  Future<bool> _writeMember(
    CapabilityToolRow row,
    ToolGroupMemberEntry member,
    bool enabled,
  ) => _write(
    row: row,
    enabled: enabled,
    // A member of the skills group is a skill key, not a tool key: writing the
    // wrong set would show a switch that the loader never reads. A connector
    // tool needs its connector beside its raw tool name.
    toolId: member.kind == ToolGroupMemberKind.skill ? null : member.id,
    skillId: member.kind == ToolGroupMemberKind.skill ? member.id : null,
    connectorId: row.isConnector ? row.daemonId : null,
    optimistic: row.isConnector
        ? (current) =>
              current.withConnectorToolEnabled(row.daemonId, member.id, enabled)
        : null,
  );

  Future<bool> _writeConnector(CapabilityToolRow row, bool enabled) => _write(
    row: row,
    enabled: enabled,
    connectorId: row.daemonId,
    optimistic: (current) => current.withConnectorEnabled(
      row.daemonId,
      enabled,
      scope: widget.scope,
    ),
  );

  /// Serializes one write behind every write already queued.
  Future<T> _serialize<T>(Future<T> Function() action) {
    final completer = Completer<T>();
    final previous = _writeTail;
    _writeTail = completer.future.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    unawaited(
      previous.whenComplete(() async {
        try {
          completer.complete(await action());
        } catch (error, stackTrace) {
          completer.completeError(error, stackTrace);
        }
      }),
    );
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
        'locked_by_global' => l10n.capabilitiesToolGroupLockedGlobally,
        'group_not_splittable' => l10n.capabilitiesToolGroupOneSwitch,
        _ => l10n.capabilitiesToolGroupWriteFailed,
      };
    }
    return l10n.capabilitiesToolGroupWriteFailed;
  }

  /// Enables or disables every editable agent group through the single path.
  Future<void> _writeAll(List<CapabilityToolRow> rows, bool enabled) async {
    final pending = rows
        .where((row) => !row.isConnector && !row.isAllTogether)
        .where((row) => !row.locked)
        .where((row) => row.enabled != enabled)
        .toList();
    if (pending.isEmpty) return;
    setState(() => _bulkRunning = true);
    for (final row in pending) {
      await _writeGroup(row, enabled);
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

  Future<void> _openRow(CapabilityToolRow row) async {
    final current = row.isConnector ? await _ensureConnectorTools(row) : row;
    if (!mounted) return;
    if (!widget.compact) {
      setState(() => _selectedRowId = current.id);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (routeContext) => CapabilityToolGroupDetailPage(
          row: current,
          busy: _busyRows.contains(current.id),
          workspaceScope: _workspaceScope,
          toolsError: _connectorToolErrors.contains(current.id),
          onToggle: (value) => _writeGroup(current, value),
          onMemberToggle: current.isAllTogether
              ? null
              : (member, value) => _writeMember(current, member, value),
          onConnectorToggle: current.isConnector
              ? (value) => _writeConnector(current, value)
              : null,
          computerUse: current.isConnector ? null : _computerUseState,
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

  /// Inspects one connector through the existing lazy path when its tools were
  /// never discovered here, then re-reads the projection.
  ///
  /// `tools.groups` itself never connects: inspection is the explicit action
  /// that lists the tools, and the runtime caches the answer for the next read.
  /// A failed inspection keeps the previously known tools and records one
  /// bounded flag instead of clearing the section.
  Future<CapabilityToolRow> _ensureConnectorTools(CapabilityToolRow row) async {
    if (row.toolsKnown) return row;
    setState(() => _busyRows.add(row.id));
    try {
      final inspection = await context.read<McpRuntimeClient>().inspectServer(
        device: widget.device,
        serverName: row.daemonId,
        scope: _workspaceScope
            ? McpConfigScope.effective
            : McpConfigScope.global,
        workspaceId: widget.workspaceId,
      );
      if (inspection.success) {
        _connectorToolErrors.remove(row.id);
      } else {
        _connectorToolErrors.add(row.id);
      }
    } catch (_) {
      _connectorToolErrors.add(row.id);
    }
    await _fetchGroups();
    if (!mounted) return row;
    setState(() => _busyRows.remove(row.id));
    return _connectorRowFor(row.daemonId) ?? row;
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

  _ToolGroupScopeHint get _scopeHint {
    // A document this build cannot honour disables the switches in either
    // scope, so the device surface needs the same explanation as a workspace.
    if (_groups?.failClosed == true) return _ToolGroupScopeHint.failClosed;
    if (!_workspaceScope) return _ToolGroupScopeHint.none;
    if (widget.workspaceId == null || widget.workspaceId!.trim().isEmpty) {
      return _ToolGroupScopeHint.noWorkspace;
    }
    if (_groups?.globalFailClosed == true) {
      return _ToolGroupScopeHint.globalFailClosed;
    }
    return _ToolGroupScopeHint.none;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final l10n = AppLocalizations.of(context)!;
    final connectors = _connectorRows(l10n);
    final agent = _agentRows(l10n);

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
                style: Theme.of(context).textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                l10n.capabilitiesToolsSubtitle(widget.device.name),
                style: TextStyle(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        Expanded(child: _buildBody(context, l10n, connectors, agent)),
      ],
    );
  }

  Widget _buildBody(
    BuildContext context,
    AppLocalizations l10n,
    List<CapabilityToolRow> connectors,
    List<CapabilityToolRow> agent,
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

    final list = _buildRowList(context, l10n, connectors, agent);
    if (widget.compact) return list;

    final selected = _selectedRowId == null
        ? null
        : [...connectors, ...agent]
            .where((row) => row.id == _selectedRowId)
            .firstOrNull;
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
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  )
                : CapabilityToolGroupDetail(
                    row: selected,
                    busy: _busyRows.contains(selected.id),
                    workspaceScope: _workspaceScope,
                    toolsError: _connectorToolErrors.contains(selected.id),
                    onToggle: (value) => _writeGroup(selected, value),
                    onMemberToggle: selected.isAllTogether
                        ? null
                        : (member, value) =>
                            _writeMember(selected, member, value),
                    onConnectorToggle: selected.isConnector
                        ? (value) => _writeConnector(selected, value)
                        : null,
                    computerUse: selected.isConnector
                        ? null
                        : _computerUseState,
                    onGrantAccess: !selected.isConnector && _canGrantComputerUse
                        ? _grantComputerUseAccess
                        : null,
                    onOpenConnectors: widget.onOpenConnectors,
                  ),
          ),
        ),
      ],
    );
  }

  Widget _buildRowList(
    BuildContext context,
    AppLocalizations l10n,
    List<CapabilityToolRow> connectors,
    List<CapabilityToolRow> agent,
  ) {
    final hint = _scopeHint;
    final writable = agent.any((row) => row.canWrite && !row.locked);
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
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        for (final row in connectors) _buildRow(l10n, row),
        _SectionLabel(l10n.capabilitiesToolGroupsAgent),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
          child: Text(
            switch (hint) {
              _ToolGroupScopeHint.noWorkspace =>
                l10n.capabilitiesToolGroupsNoWorkspace,
              _ToolGroupScopeHint.failClosed ||
              _ToolGroupScopeHint.globalFailClosed =>
                l10n.capabilitiesToolGroupNewerAgent,
              _ToolGroupScopeHint.none when _workspaceScope =>
                l10n.capabilitiesToolGroupsWorkspace(
                  widget.workspaceName ?? '',
                ),
              _ => l10n.capabilitiesToolGroupsGlobalScope,
            },
            key: const Key('capabilities_tool_groups_scope'),
            style: TextStyle(
              color: Theme.of(context).colorScheme.onSurfaceVariant,
              fontSize: 12,
            ),
          ),
        ),
        if (agent.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Text(
              l10n.capabilitiesToolGroupsEmptyAgent,
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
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
                      ? () => unawaited(_writeAll(agent, true))
                      : null,
                  child: Text(l10n.capabilitiesToolGroupsEnableAll),
                ),
                TextButton(
                  key: const Key('capabilities_tool_groups_disable_all'),
                  onPressed: writable && !_bulkRunning
                      ? () => unawaited(_writeAll(agent, false))
                      : null,
                  child: Text(l10n.capabilitiesToolGroupsDisableAll),
                ),
              ],
            ),
          ),
        for (final row in agent) _buildRow(l10n, row),
      ],
    );
  }

  Widget _buildRow(AppLocalizations l10n, CapabilityToolRow row) {
    final busy = _busyRows.contains(row.id);
    return ListTile(
      key: Key('capabilities_tool_group_${row.id}'),
      dense: true,
      selected: !widget.compact && _selectedRowId == row.id,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      leading: Icon(
        toolGroupIcon(row.daemonId, connector: row.isConnector),
        size: 20,
      ),
      title: Text(row.label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: Text(
        row.isConnector
            ? l10n.capabilitiesToolGroupConnector
            : row.isAllTogether
            ? l10n.capabilitiesToolGroupToolCountOneSwitch(row.toolCount ?? 0)
            : l10n.capabilitiesToolGroupToolCount(row.toolCount ?? 0),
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
          if (row.locked)
            const Padding(
              padding: EdgeInsets.only(right: 6),
              child: Icon(Icons.lock_outline, size: 16),
            ),
          Chip(
            label: Text(
              row.enabled
                  ? l10n.capabilitiesToolGroupEnabled
                  : l10n.capabilitiesToolGroupDisabled,
            ),
          ),
        ],
      ),
      onTap: () => _openRow(row),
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
