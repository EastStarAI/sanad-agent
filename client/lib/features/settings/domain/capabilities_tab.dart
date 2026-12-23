/// The three tabs hosted by the single capabilities destination.
///
/// Connectors comes first because it is the tab the page opens on: the
/// connector directory is the main reason a user visits Capabilities.
enum CapabilityTab {
  connectors('connectors'),
  skills('skills'),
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
    return CapabilityTab.fromWire(tab) ?? CapabilityTab.connectors;
  }
  return _capabilitySectionAliases[section];
}

/// The tab a route explicitly names, if any.
///
/// A bare `?section=capabilities` names the destination but not a tab, so a
/// remembered in-session selection may win; legacy section aliases name their
/// owning tab outright.
CapabilityTab? namedCapabilityTab({String? section, String? tab}) {
  if (section == null) return null;
  if (section == 'capabilities') return CapabilityTab.fromWire(tab);
  return _capabilitySectionAliases[section];
}

/// In-memory capabilities tab selection owned above the Settings destination
/// switch so remounting `/settings` restores it within one launch.
///
/// Nothing here is persisted to disk: a new launch starts on Connectors unless
/// a route names another tab.
class CapabilitiesTabMemory {
  CapabilityTab? _selected;

  /// The last tab the user settled on in this launch, if any.
  CapabilityTab? get selected => _selected;

  /// Remembers [tab] as the current in-session selection.
  void remember(CapabilityTab tab) {
    _selected = tab;
  }

  /// Forgets the selection, used by tests that reset an in-memory session.
  void clear() {
    _selected = null;
  }
}
