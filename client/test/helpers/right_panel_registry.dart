import 'package:flutter/widgets.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';

/// A right panel registry with one simple body and label per tab kind, so
/// widget tests can exercise the presentation without the real tabs.
RightPanelTabRegistry buildTestRightPanelRegistry() {
  return RightPanelTabRegistry()
    ..register(
      RightPanelTabKind.conversationDetails,
      builder: (context, tab) => const Text('details body'),
      label: (context, tab) => 'Details',
    )
    ..register(
      RightPanelTabKind.file,
      builder: (context, tab) => Text('file body ${tab.id}'),
      label: (context, tab) => tab.id,
    );
}
