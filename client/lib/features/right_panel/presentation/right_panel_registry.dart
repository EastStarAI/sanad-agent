import 'package:flutter/widgets.dart';

import '../domain/right_panel_tab.dart';

/// Declares whether a tab kind can be opened from the panel's plus menu.
class RightPanelTabMenuEntry {
  const RightPanelTabMenuEntry({
    required this.icon,
    required this.tab,
    this.isAvailable,
  });

  final IconData icon;
  final RightPanelTab tab;
  final bool Function(BuildContext context)? isAvailable;
}

/// Builds the body of one tab.
typedef RightPanelTabBuilder = Widget Function(BuildContext context, RightPanelTab tab);

/// Resolves the visible label of one tab. Localized labels come from here
/// because the tab model itself holds no display text.
typedef RightPanelTabLabel = String Function(BuildContext context, RightPanelTab tab);

/// The body, label, and optional plus-menu entry one tab kind renders with.
typedef RightPanelTabRegistration = ({
  RightPanelTabBuilder builder,
  RightPanelTabLabel label,
  RightPanelTabMenuEntry? menu,
});

/// Maps a tab kind to its body, label, and optional plus-menu entry.
///
/// The host and the sheet render whatever is registered, so a later plan adds
/// a tab kind without touching either presentation.
class RightPanelTabRegistry {
  final Map<RightPanelTabKind, RightPanelTabRegistration> _registrations =
      <RightPanelTabKind, RightPanelTabRegistration>{};

  void register(
    RightPanelTabKind kind, {
    required RightPanelTabBuilder builder,
    required RightPanelTabLabel label,
    RightPanelTabMenuEntry? menu,
  }) {
    _registrations[kind] = (builder: builder, label: label, menu: menu);
  }

  /// Menu-addable tab kinds available in [context], in registration order.
  List<({RightPanelTabKind kind, IconData icon, RightPanelTab tab})> menuItems(BuildContext context) => [
    for (final entry in _registrations.entries)
      if (entry.value.menu != null && (entry.value.menu!.isAvailable?.call(context) ?? true))
        (kind: entry.key, icon: entry.value.menu!.icon, tab: entry.value.menu!.tab),
  ];

  String labelFor(BuildContext context, RightPanelTab tab) => _registrations[tab.kind]?.label(context, tab) ?? tab.id;

  Widget build(BuildContext context, RightPanelTab tab) =>
      _registrations[tab.kind]?.builder(context, tab) ?? const SizedBox.shrink();
}
