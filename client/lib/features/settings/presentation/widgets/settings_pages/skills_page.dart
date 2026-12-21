import 'package:flutter/material.dart';
import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/features/conversations/domain/models/device_workspace.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/data/device_skills_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';

class SkillsPage extends StatefulWidget {
  const SkillsPage({super.key, required this.device, this.workspace});
  final DeviceConfig device;
  final DeviceWorkspace? workspace;

  @override
  State<SkillsPage> createState() => _SkillsPageState();
}

class _SkillsPageState extends State<SkillsPage>
    with AutomaticKeepAliveClientMixin {
  late Future<List<DeviceSkillEntry>> _skills;

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _skills = _loadSkills();
  }

  @override
  void didUpdateWidget(SkillsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.device.id != widget.device.id ||
        oldWidget.workspace?.id != widget.workspace?.id) {
      _skills = _loadSkills();
    }
  }

  Future<List<DeviceSkillEntry>> _loadSkills() =>
      getIt<DeviceSkillsClient>().list(
        widget.device,
        workspaceId: widget.workspace?.id,
      );

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder<List<DeviceSkillEntry>>(
      future: _skills,
      builder: (context, snapshot) {
        final title = widget.workspace == null
            ? 'Skills'
            : '${widget.workspace!.name} Skills';
        final subtitle = widget.workspace == null
            ? 'User-level skills available on ${widget.device.name}.'
            : 'Workspace and inherited device skills. Workspace skills take precedence when names match.';
        return PageFrame(
          title: title,
          subtitle: subtitle,
          child: snapshot.connectionState != ConnectionState.done
              ? const LinearProgressIndicator()
              : snapshot.hasError
              ? SettingsCard(child: Text(snapshot.error.toString()))
              : SkillList(
                  skills: snapshot.data ?? const [],
                  workspaceScoped: widget.workspace != null,
                ),
        );
      },
    );
  }
}

class SkillList extends StatelessWidget {
  const SkillList({
    super.key,
    required this.skills,
    required this.workspaceScoped,
  });
  final List<DeviceSkillEntry> skills;
  final bool workspaceScoped;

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
                skill.active ? Icons.auto_awesome : Icons.visibility_off_outlined,
              ),
              title: Text(skill.name),
              subtitle: Text(
                skill.description ??
                    (skill.shadowedBy == null
                        ? l10n.skillsNoDescription
                        : l10n.skillsShadowedBy(skill.shadowedBy!)),
              ),
              trailing: Chip(
                label: Text(_originLabel(skill.origin, workspaceScoped)),
              ),
            ),
          ),
          const SizedBox(height: 10),
        ],
      ],
    );
  }

  String _originLabel(String origin, bool workspaceScoped) {
    final normalized = origin.toLowerCase();
    if (workspaceScoped && normalized.contains('workspace')) return 'Workspace';
    return 'Device';
  }
}
