import 'package:flutter/widgets.dart';

import '../domain/right_panel_tab.dart';

/// Builds the body of one tab.
typedef RightPanelTabBuilder = Widget Function(BuildContext context, RightPanelTab tab);

/// Resolves the visible label of one tab. Localized labels come from here
/// because the tab model itself holds no display text.
typedef RightPanelTabLabel = String Function(BuildContext context, RightPanelTab tab);

/// The body and label one tab kind renders with.
typedef RightPanelTabRegistration = ({RightPanelTabBuilder builder, RightPanelTabLabel label});

/// Maps a tab kind to its body and label.
///
/// The host and the sheet render whatever is registered, so a later plan adds
/// a tab kind without touching either presentation.
class RightPanelTabRegistry {
  final Map<RightPanelTabKind, RightPanelTabRegistration> _registrations = <RightPanelTabKind, RightPanelTabRegistration>{};

  void register(
    RightPanelTabKind kind, {
    required RightPanelTabBuilder builder,
    required RightPanelTabLabel label,
  }) {
    _registrations[kind] = (builder: builder, label: label);
  }

  String labelFor(BuildContext context, RightPanelTab tab) => _registrations[tab.kind]?.label(context, tab) ?? tab.id;

  Widget build(BuildContext context, RightPanelTab tab) =>
      _registrations[tab.kind]?.builder(context, tab) ?? const SizedBox.shrink();
}
