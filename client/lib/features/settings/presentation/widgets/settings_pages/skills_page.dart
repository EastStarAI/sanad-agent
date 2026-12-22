import 'dart:async';

import 'package:flutter/material.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/devices/data/device_command_client.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_skills_client.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/toast_utils.dart';

import '../settings_widgets.dart';

/// The Skills tab: installed skills with their origin, visibility, and the
/// switch for the inspected scope.
///
/// The listing comes from the skills inventory, which reports the effective
/// answer (`available`). The per-skill switch is the same tool-control document
/// the Tools tab writes: the device baseline in global scope, one workspace's
/// narrowing in workspace scope. A skill the baseline switched off is reported
/// locked in a workspace instead of offering an override.
class SkillsPage extends StatefulWidget {
  const SkillsPage({
    super.key,
    required this.device,
    this.workspaceId,
    this.workspaceName,
    this.scope = ToolControlScope.workspace,
  });

  final DeviceConfig device;

  /// The workspace whose narrowing this surface reads and writes.
  final String? workspaceId;

  /// Display name of [workspaceId], used by the title and the scope note.
  final String? workspaceName;

  /// Whether this surface writes the baseline or one workspace's narrowing.
  final ToolControlScope scope;

  @override
  State<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<SkillsPage>
    with AutomaticKeepAliveClientMixin {
  late Future<List<DeviceSkillEntry>> _skills;
  ToolGroupSnapshot? _controls;
  final Set<String> _busy = <String>{};

  bool get _workspaceScope => widget.scope == ToolControlScope.workspace;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _skills = _loadSkills();
    unawaited(_loadControls());
  }

  @override
  void didUpdateWidget(SkillsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id ||
        oldWidget.workspaceId != widget.workspaceId ||
        oldWidget.scope != widget.scope) {
      _controls = null;
      _skills = _loadSkills();
      unawaited(_loadControls());
    }
  }

  Future<List<DeviceSkillEntry>> _loadSkills() =>
      getIt<DeviceSkillsClient>().list(
        widget.device,
        workspaceId: widget.workspaceId,
      );

  Future<void> _loadControls() async {
    if (!widget.device.isOnline) return;
    try {
      final snapshot = await getIt<ToolGroupsClient>().list(
        widget.device,
        workspaceId: widget.workspaceId,
        scope: widget.scope,
      );
      if (!mounted) return;
      setState(() => _controls = snapshot);
    } catch (_) {
      // The listing stays usable without the per-skill switches; a failed
      // control read is not a reason to hide installed skills.
    }
  }

  Future<void> _setSkill(String name, bool enabled) async {
    final l10n = AppLocalizations.of(context)!;
    final previous = _controls;
    setState(() {
      _busy.add(name);
      _controls = _controls?.withSkillEnabled(name, enabled);
    });
    try {
      final snapshot = await getIt<ToolGroupsClient>().setGroup(
        widget.device,
        groupId: 'skills',
        enabled: enabled,
        workspaceId: widget.workspaceId,
        scope: widget.scope,
        skillId: name,
      );
      if (mounted) setState(() => _controls = snapshot);
    } catch (error) {
      if (!mounted) return;
      setState(() => _controls = previous);
      ToastUtils.showError(context, _failureMessage(l10n, error));
    } finally {
      if (mounted) setState(() => _busy.remove(name));
    }
  }

  String _failureMessage(AppLocalizations l10n, Object error) {
    if (error is DeviceCommandException) {
      return switch (error.code) {
        'locked_by_global' => l10n.capabilitiesToolGroupLockedGlobally,
        'unsupported_document' => l10n.capabilitiesToolGroupNewerAgent,
        'forbidden' => l10n.capabilitiesToolGroupOwnerRequired,
        _ => l10n.capabilitiesToolGroupWriteFailed,
      };
    }
    return l10n.capabilitiesToolGroupWriteFailed;
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder<List<DeviceSkillEntry>>(
      future: _skills,
      builder: (context, snapshot) {
        final l10n = AppLocalizations.of(context)!;
        final workspaceName = widget.workspaceName;
        final title = _workspaceScope && workspaceName != null
            ? l10n.skillsForWorkspace(workspaceName)
            : l10n.skills;
        final subtitle = _workspaceScope
            ? l10n.skillsWorkspaceSubtitle
            : l10n.skillsGlobalSubtitle(widget.device.name);
        return PageFrame(
          title: title,
          subtitle: subtitle,
          child: snapshot.connectionState != ConnectionState.done
              ? const LinearProgressIndicator()
              : snapshot.hasError
              ? SettingsCard(child: Text(snapshot.error.toString()))
              : Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _scopeNote(l10n),
                    const SizedBox(height: 12),
                    SkillList(
                      skills: snapshot.data ?? const [],
                      controls: _controls,
                      workspaceScope: _workspaceScope,
                      busy: _busy,
                      onToggle: _setSkill,
                    ),
                  ],
                ),
        );
      },
    );
  }

  Widget _scopeNote(AppLocalizations l10n) {
    final text = switch (null) {
      // An unreadable document disables the switches in either scope, so the
      // device page gets the same explanation as a workspace page.
      _ when _controls?.failClosed == true => l10n.capabilitiesToolGroupNewerAgent,
      _ when _controls?.globalFailClosed == true =>
        l10n.capabilitiesToolGroupNewerAgent,
      _ when !_workspaceScope => l10n.capabilitiesToolGroupsGlobalScope,
      _ when widget.workspaceId == null =>
        l10n.capabilitiesToolGroupsNoWorkspace,
      _ => l10n.capabilitiesToolGroupsWorkspace(widget.workspaceName ?? ''),
    };
    return Text(
      text,
      key: const Key('skills_scope_note'),
      style: TextStyle(
        color: Theme.of(context).colorScheme.onSurfaceVariant,
        fontSize: 12,
      ),
    );
  }
}

class SkillList extends StatelessWidget {
  const SkillList({
    super.key,
    required this.skills,
    required this.workspaceScope,
    this.controls,
    this.busy = const <String>{},
    this.onToggle,
  });

  final List<DeviceSkillEntry> skills;
  final bool workspaceScope;
  final ToolGroupSnapshot? controls;
  final Set<String> busy;
  final Future<void> Function(String name, bool enabled)? onToggle;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    if (skills.isEmpty) {
      return SettingsCard(child: Text(l10n.skillsNoneFound));
    }
    return Column(
      children: [
        for (final skill in skills) ...[
          SettingsCard(
            child: ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                !skill.available
                    ? Icons.block
                    : skill.active
                    ? Icons.auto_awesome
                    : Icons.visibility_off_outlined,
              ),
              title: Text(skill.name),
              subtitle: Text(
                skill.description ??
                    (skill.shadowedBy == null
                        ? l10n.skillsNoDescription
                        : l10n.skillsShadowedBy(skill.shadowedBy!)),
              ),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!skill.available)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: Chip(
                        label: Text(l10n.skillsUnavailable),
                      ),
                    ),
                  Chip(label: Text(_originLabel(skill.origin, workspaceScope))),
                  _buildSwitch(context, skill),
                ],
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  Widget _buildSwitch(BuildContext context, DeviceSkillEntry skill) {
    final control = controls?.skillFor(skill.name);
    if (control == null) return const SizedBox.shrink();
    final locked = workspaceScope && control.locked;
    final value = workspaceScope ? control.workspaceEnabled : control.globalEnabled;
    final canWrite = (controls?.canWrite ?? false) && onToggle != null;
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: SizedBox(
        width: 52,
        child: Switch(
          key: Key('skill_switch_${skill.name}'),
          value: value,
          onChanged: canWrite && !locked && !busy.contains(skill.name)
              ? (enabled) => onToggle!(skill.name, enabled)
              : null,
        ),
      ),
    );
  }

  String _originLabel(String origin, bool workspaceScoped) {
    final normalized = origin.toLowerCase();
    if (workspaceScoped && normalized.contains('workspace')) return 'Workspace';
    return 'Device';
  }
}
