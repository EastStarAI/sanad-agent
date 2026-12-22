import 'package:flutter/widgets.dart';

import '../domain/right_panel_tab.dart';

/// Builds the body of one tab.
typedef RightPanelTabBuilder = Widget Function(BuildContext context, RightPanelTab tab);

/// Resolves the visible label of one tab. Localized labels come from here
/// because the tab model itself holds no display text.
typedef RightPanelTabLabel = String Function(BuildContext context, RightPanelTab tab);

class _RightPanelTabRegistration {
  final RightPanelTabBuilder builder;
  final RightPanelTabLabel label;

  const _RightPanelTabRegistration({required this.builder, required this.label});
}

/// Maps a tab kind to its body and label.
///
/// The host and the sheet render whatever is registered, so a later plan adds
/// a tab kind without touching either presentation.
class RightPanelTabRegistry {
  final Map<RightPanelTabKind, _RightPanelTabRegistration> _registrations =
      <RightPanelTabKind, _RightPanelTabRegistration>{};

  void register(
    RightPanelTabKind kind, {
    required RightPanelTabBuilder builder,
    required RightPanelTabLabel label,
  }) {
    _registrations[kind] = _RightPanelTabRegistration(builder: builder, label: label);
  }

  bool isRegistered(RightPanelTabKind kind) => _registrations.containsKey(kind);

  String labelFor(BuildContext context, RightPanelTab tab) =>
      _registrations[tab.kind]?.label(context, tab) ?? tab.id;

  Widget build(BuildContext context, RightPanelTab tab) =>
      _registrations[tab.kind]?.builder(context, tab) ?? const SizedBox.shrink();
}
