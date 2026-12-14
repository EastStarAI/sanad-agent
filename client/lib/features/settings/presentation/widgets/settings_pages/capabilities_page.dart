import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/presentation/screens/connectors_tab_screen.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../settings_widgets.dart';
import 'capabilities_tools_tab.dart';
import 'skills_page.dart';

/// The three tabs hosted by the single capabilities destination.
enum CapabilityTab {
  skills('skills'),
  connectors('connectors'),
  tools('tools');

  const CapabilityTab(this.wireValue);

  /// Route token used by `?tab=` and by the legacy `?section=` aliases.
  final String wireValue;

  static CapabilityTab? fromWire(String? value) =>
      values.where((tab) => tab.wireValue == value).firstOrNull;
}

/// Section tokens that used to name a capability destination of their own.
///
/// Connector management and Skills are no longer separate Settings entries, so
/// their old `?section=` tokens keep working as aliases for the owning tab of
/// the capabilities page instead of 404-ing or opening a second entry.
const Map<String, CapabilityTab> _capabilitySectionAliases = <String, CapabilityTab>{
  'mcp': CapabilityTab.connectors,
  'connectors': CapabilityTab.connectors,
  'skills': CapabilityTab.skills,
  'tools': CapabilityTab.tools,
};

/// Resolves the capabilities tab a Settings route asks for.
///
/// Returns null when [section] names another destination, so the caller keeps
/// its existing resolution.
CapabilityTab? resolveCapabilityTab({String? section, String? tab}) {
  if (section == null) return null;
  if (section == 'capabilities') {
    return CapabilityTab.fromWire(tab) ?? CapabilityTab.skills;
  }
  return _capabilitySectionAliases[section];
}

/// One capabilities page hosting Skills, Connectors, and Tools.
///
/// Each tab keeps the state ownership of the surface it renders: the Skills
/// page, the connectors tab, and the Tools tab own their reads, drafts, and
/// polling, and the page passes each one the device plus, for the
/// workspace-scoped Tools tab, the inspected workspace.
class CapabilitiesPage extends StatefulWidget {
  const CapabilitiesPage({
    super.key,
    required this.device,
    this.initialTab = CapabilityTab.skills,
    this.workspaceId,
    this.workspaceName,
    this.onTabChanged,
  });

  final DeviceConfig device;

  /// The workspace whose tool groups the Tools tab reads and writes.
  final String? workspaceId;

  /// Display name of [workspaceId], so the Tools tab names its scope.
  final String? workspaceName;

  /// The tab the page opens on. The selection is not persisted across launches.
  final CapabilityTab initialTab;

  /// Reports the tab the user settled on so the host route keeps its intent.
  final ValueChanged<CapabilityTab>? onTabChanged;

  @override
  State<CapabilitiesPage> createState() => _CapabilitiesPageState();
}

class _CapabilitiesPageState extends State<CapabilitiesPage> with SingleTickerProviderStateMixin {
  late final TabController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TabController(
      length: CapabilityTab.values.length,
      vsync: this,
      initialIndex: widget.initialTab.index,
    )..addListener(_handleTabChanged);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_handleTabChanged)
      ..dispose();
    super.dispose();
  }

  void _handleTabChanged() {
    if (_controller.indexIsChanging) return;
    widget.onTabChanged?.call(CapabilityTab.values[_controller.index]);
  }

  void _selectTab(CapabilityTab tab) => _controller.animateTo(tab.index);

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context)!;
    return LayoutBuilder(
      builder: (context, constraints) {
        final compact = SettingsLayout.isCompact(constraints.maxWidth);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Material(
              color: Colors.transparent,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(28, 24, 28, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          l10n.capabilities,
                          style: Theme.of(context).textTheme.headlineMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          l10n.capabilitiesSubtitle(widget.device.name),
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  TabBar(
                    key: const Key('capabilities_tab_strip'),
                    controller: _controller,
                    // A compact strip scrolls horizontally instead of squeezing
                    // three labels into a phone width.
                    isScrollable: compact,
                    tabAlignment: compact ? TabAlignment.start : TabAlignment.fill,
                    tabs: [
                      Tab(key: const Key('capabilities_tab_skills'), text: l10n.skills),
                      Tab(
                        key: const Key('capabilities_tab_connectors'),
                        text: l10n.capabilitiesTabConnectors,
                      ),
                      Tab(key: const Key('capabilities_tab_tools'), text: l10n.capabilitiesTabTools),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              child: TabBarView(
                controller: _controller,
                children: [
                  SkillsPage(device: widget.device),
                  ConnectorsTabScreen(device: widget.device),
                  CapabilityToolsTab(
                    device: widget.device,
                    compact: compact,
                    workspaceId: widget.workspaceId,
                    workspaceName: widget.workspaceName,
                    onOpenConnectors: () => _selectTab(CapabilityTab.connectors),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
