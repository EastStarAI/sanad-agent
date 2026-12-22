import 'package:flutter/material.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/mcp/presentation/screens/connectors_tab_screen.dart';
import 'package:sanad_client/features/settings/data/tool_groups_client.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../../domain/capabilities_tab.dart';
import '../settings_widgets.dart';
import 'capabilities_tools_tab.dart';
import 'skills_page.dart';

export '../../../domain/capabilities_tab.dart';

/// One capabilities page hosting Connectors, Skills, and Tools.
///
/// Each tab keeps the state ownership of the surface it renders: the Skills
/// page, the connectors tab, and the Tools tab own their reads, drafts, and
/// polling, and the page passes each one the device plus the scope it writes.
class CapabilitiesPage extends StatefulWidget {
  const CapabilitiesPage({
    super.key,
    required this.device,
    this.initialTab = CapabilityTab.connectors,
    this.workspaceId,
    this.workspaceName,
    this.scope = ToolControlScope.workspace,
    this.onTabChanged,
    this.headerLeading,
  });

  final DeviceConfig device;

  /// The workspace whose narrowing this surface reads and writes.
  final String? workspaceId;

  /// Display name of [workspaceId], so the Tools tab names its scope.
  final String? workspaceName;

  /// Whether this page edits the device baseline or a workspace's narrowing.
  final ToolControlScope scope;

  /// The tab the page opens on. The selection is not persisted across launches.
  final CapabilityTab initialTab;

  /// Reports the tab the user settled on so the host route keeps its intent.
  final ValueChanged<CapabilityTab>? onTabChanged;

  /// Optional control rendered before the page title, such as the Back action
  /// of the main-pane surface on a compact layout.
  final Widget? headerLeading;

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
  void didUpdateWidget(CapabilitiesPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initialTab == widget.initialTab) return;
    // An external intent change selects its tab, but never interrupts the
    // controller's own tab animation.
    if (_controller.indexIsChanging) return;
    if (_controller.index == widget.initialTab.index) return;
    _controller.index = widget.initialTab.index;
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
                    padding: EdgeInsets.fromLTRB(
                      widget.headerLeading == null ? 28 : 8,
                      24,
                      28,
                      12,
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (widget.headerLeading != null) widget.headerLeading!,
                        Expanded(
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
                      Tab(
                        key: const Key('capabilities_tab_connectors'),
                        text: l10n.capabilitiesTabConnectors,
                      ),
                      Tab(key: const Key('capabilities_tab_skills'), text: l10n.skills),
                      Tab(key: const Key('capabilities_tab_tools'), text: l10n.capabilitiesTabTools),
                    ],
                  ),
                ],
              ),
            ),
            Expanded(
              // The tab strip is chrome; the tab content keeps a deliberate
              // gap below it so the search/header row never touches the
              // indicator, on wide and compact layouts alike.
              child: Padding(
                padding: const EdgeInsets.only(top: 12),
                child: TabBarView(
                  controller: _controller,
                  children: [
                    ConnectorsTabScreen(
                      device: widget.device,
                      workspaceId: widget.workspaceId,
                      workspaceName: widget.workspaceName,
                    ),
                    SkillsPage(
                      device: widget.device,
                      workspaceId: widget.workspaceId,
                      workspaceName: widget.workspaceName,
                      scope: widget.scope,
                    ),
                    CapabilityToolsTab(
                      device: widget.device,
                      compact: compact,
                      workspaceId: widget.workspaceId,
                      workspaceName: widget.workspaceName,
                      scope: widget.scope,
                      onOpenConnectors: () => _selectTab(CapabilityTab.connectors),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
