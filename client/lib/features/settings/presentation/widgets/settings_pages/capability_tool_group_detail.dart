import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import 'capability_tool_group_models.dart';

/// The device state the computer-use group reports beside its switch.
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

/// The detail surface for one tool row.
///
/// It owns the group's switch: the list row states the value and this surface
/// changes it, so one setting never has two writable controls. A per-tool group
/// also lists its members, each with its own switch; an all-together group
/// renders them as read-only mirrors of the single switch. For computer use the
/// same surface carries the permission state and the single grant action.
class CapabilityToolGroupDetail extends StatelessWidget {
  const CapabilityToolGroupDetail({
    super.key,
    required this.row,
    required this.busy,
    required this.workspaceScope,
    required this.onToggle,
    this.toolsError = false,
    this.onMemberToggle,
    this.onConnectorToggle,
    this.computerUse,
    this.onGrantAccess,
    this.onOpenConnectors,
  });

  final CapabilityToolRow row;
  final bool busy;
  final bool workspaceScope;

  /// True when this connector's tool inspection failed: known tools stay,
  /// only the missing part is explained, and writes stay disabled until the
  /// inventory is confirmed.
  final bool toolsError;

  /// Writes the group's new value and reports whether the Agent accepted it.
  final Future<bool> Function(bool enabled) onToggle;

  /// Writes one member key. Absent for an all-together group.
  final Future<bool> Function(ToolGroupMemberEntry member, bool enabled)?
  onMemberToggle;

  /// Writes the connector's local narrowing.
  final Future<bool> Function(bool enabled)? onConnectorToggle;

  final CapabilityComputerUseState? computerUse;
  final Future<void> Function()? onGrantAccess;
  final VoidCallback? onOpenConnectors;

  bool get _isComputerUse => row.id == 'core:computer_use';

  /// Only a connector row is affected by a failed connector-tool inspection.
  bool get _connectorToolsFailed => row.isConnector && toolsError;

  /// The value of the one switch this surface owns.
  bool get _switchValue =>
      workspaceScope ? row.enabled : row.globalEnabled;

  bool get _switchEnabled => row.canWrite && !busy && !row.locked;

  /// Whether the one switch of this row may write, whichever owner it has.
  bool get _canToggleRow =>
      _switchEnabled &&
      !_connectorToolsFailed &&
      (!row.isConnector || onConnectorToggle != null);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    final theme = Theme.of(context);
    final state = _isComputerUse ? computerUse : null;
    final memberOn = row.isConnector && workspaceScope
        ? row.workspaceEnabled
        : (workspaceScope ? row.enabled : row.globalEnabled);
    return Column(
      key: const Key('capabilities_tool_group_detail'),
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          row.label,
          style: theme.textTheme.titleLarge?.copyWith(
            fontWeight: FontWeight.w700,
          ),
        ),
        if (row.description.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(
            row.description,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            Chip(
              label: Text(
                row.isConnector
                    ? l10n.capabilitiesToolGroupConnector
                    : l10n.capabilitiesToolGroupAgent,
              ),
            ),
            Chip(
              label: Text(
                row.enabled
                    ? l10n.capabilitiesToolGroupEnabled
                    : l10n.capabilitiesToolGroupDisabled,
              ),
            ),
            if (row.toolCount != null)
              Chip(
                label: Text(
                  l10n.capabilitiesToolGroupToolCount(row.toolCount!),
                ),
              ),
            if (row.isAllTogether)
              Chip(label: Text(l10n.capabilitiesToolGroupOneSwitch)),
          ],
        ),
        if (row.isConnector && toolsError) ...[
          const SizedBox(height: 10),
          _ScopeNote(
            key: const Key('capabilities_connector_tools_error'),
            icon: Icons.error_outline,
            text: l10n.capabilitiesConnectorToolsUnavailable,
          ),
        ],
        if (row.locked) ...[
          const SizedBox(height: 10),
          _ScopeNote(
            key: const Key('capabilities_tool_group_locked_note'),
            icon: Icons.lock_outline,
            text: l10n.capabilitiesToolGroupLockedGlobally,
          ),
        ],
        const SizedBox(height: 12),
        SwitchListTile(
          key: Key('capabilities_tool_group_switch_${row.id}'),
          contentPadding: EdgeInsets.zero,
          title: Text(l10n.capabilitiesToolGroupSwitchTitle),
          subtitle: Text(
            row.isConnector
                ? (workspaceScope
                      ? l10n.capabilitiesToolGroupConnectorNarrowNote
                      : l10n.capabilitiesToolGroupConnectorGlobalNote)
                : (workspaceScope
                      ? l10n.capabilitiesToolGroupWorkspaceSwitchNote
                      : l10n.capabilitiesToolGroupGlobalSwitchNote),
          ),
          value: row.isConnector && workspaceScope
              ? row.workspaceEnabled
              : _switchValue,
          onChanged: _canToggleRow
              ? (value) => unawaited(
                  row.isConnector ? onConnectorToggle!(value) : onToggle(value),
                )
              : null,
        ),
        if (row.members.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            row.isConnector
                ? l10n.capabilitiesConnectorToolsTitle
                : row.isAllTogether
                ? l10n.capabilitiesToolGroupMembersMirrored
                : l10n.capabilitiesToolGroupMembers,
            style: theme.textTheme.labelLarge?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 4),
          for (final member in row.members)
            row.isAllTogether
                ? ListTile(
                    key: Key('capabilities_tool_member_${row.id}_${member.id}'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      member.enabled
                          ? Icons.check_circle_outline
                          : Icons.remove_circle_outline,
                      size: 18,
                    ),
                    title: Text(member.id),
                    trailing: Chip(
                      label: Text(
                        member.enabled
                            ? l10n.capabilitiesToolGroupEnabled
                            : l10n.capabilitiesToolGroupDisabled,
                      ),
                    ),
                  )
                : SwitchListTile(
                    key: Key('capabilities_tool_member_switch_${row.id}_${member.id}'),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(member.id),
                    subtitle: !member.editable
                        ? Text(l10n.capabilitiesConnectorToolConfigNote)
                        : member.locked
                        ? Text(l10n.capabilitiesToolGroupLockedGlobally)
                        : null,
                    value: member.enabled,
                    onChanged:
                        row.canWrite &&
                            !busy &&
                            !_connectorToolsFailed &&
                            !member.locked &&
                            member.editable &&
                            !row.locked &&
                            memberOn &&
                            onMemberToggle != null
                        ? (value) => unawaited(onMemberToggle!(member, value))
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
          row.isConnector
              ? l10n.capabilitiesToolGroupConnectorNote
              : row.isAllTogether
              ? l10n.capabilitiesToolGroupAllTogetherNote
              : l10n.capabilitiesToolGroupAgentNote,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        if (row.isConnector && onOpenConnectors != null) ...[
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
          onPressed: onGrantAccess == null || busy
              ? null
              : () => unawaited(onGrantAccess!()),
          icon: const Icon(Icons.key_outlined, size: 18),
          label: Text(l10n.capabilitiesComputerUseGrantAccess),
        ),
      ],
    );
  }
}

class _ScopeNote extends StatelessWidget {
  const _ScopeNote({super.key, required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Icon(icon, size: 16, color: theme.colorScheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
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
class CapabilityToolGroupDetailPage extends StatefulWidget {
  const CapabilityToolGroupDetailPage({
    super.key,
    required this.row,
    required this.busy,
    required this.workspaceScope,
    required this.onToggle,
    this.toolsError = false,
    this.onMemberToggle,
    this.onConnectorToggle,
    this.computerUse,
    this.onGrantAccess,
    this.onOpenConnectors,
  });

  final CapabilityToolRow row;
  final bool busy;
  final bool workspaceScope;
  final bool toolsError;
  final Future<bool> Function(bool enabled) onToggle;
  final Future<bool> Function(ToolGroupMemberEntry member, bool enabled)?
  onMemberToggle;
  final Future<bool> Function(bool enabled)? onConnectorToggle;
  final CapabilityComputerUseState? computerUse;
  final Future<void> Function()? onGrantAccess;
  final VoidCallback? onOpenConnectors;

  @override
  State<CapabilityToolGroupDetailPage> createState() =>
      _CapabilityToolGroupDetailPageState();
}

class _CapabilityToolGroupDetailPageState
    extends State<CapabilityToolGroupDetailPage> {
  late bool _enabled = widget.row.enabled;
  bool _busy = false;

  @override
  void didUpdateWidget(CapabilityToolGroupDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.row.enabled != widget.row.enabled) {
      _enabled = widget.row.enabled;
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
            row: CapabilityToolRow(
              id: widget.row.id,
              daemonId: widget.row.daemonId,
              label: widget.row.label,
              description: widget.row.description,
              kind: widget.row.kind,
              controlKind: widget.row.controlKind,
              enabled: _enabled,
              globalEnabled: widget.row.globalEnabled,
              workspaceEnabled: widget.row.workspaceEnabled,
              locked: widget.row.locked,
              canWrite: widget.row.canWrite,
              toolCount: widget.row.toolCount,
              members: widget.row.members,
              copyKey: widget.row.copyKey,
              ownerEnabled: widget.row.ownerEnabled,
              toolsKnown: widget.row.toolsKnown,
            ),
            busy: _busy || widget.busy,
            workspaceScope: widget.workspaceScope,
            toolsError: widget.toolsError,
            onToggle: _toggle,
            onMemberToggle: widget.onMemberToggle,
            onConnectorToggle: widget.onConnectorToggle,
            computerUse: widget.computerUse,
            onGrantAccess: widget.onGrantAccess,
            onOpenConnectors: widget.onOpenConnectors,
          ),
        ),
      ),
    );
  }
}
