import 'package:flutter/widgets.dart';

/// The device product surface the chrome is presenting beside its sidebar.
///
/// The sidebar belongs to the device chrome, not to one page: the conversation
/// route and the Schedules/Capabilities routes all render inside it. The page
/// layer states which surface owns the main pane, and the sidebar uses that one
/// value to decide which row is selected and whether a conversation row may
/// keep its selection highlight.
enum DeviceProductSurface {
  /// A conversation (session, new conversation, or the device list).
  conversation,

  /// The Schedules page.
  schedules,

  /// The Capabilities page.
  capabilities,
}

/// Provides the active [DeviceProductSurface] to the chrome's descendants.
///
/// The route builders install this scope around the hosted page, so sidebar
/// rows never read the router themselves and stay testable on their own.
class DeviceProductSurfaceScope extends InheritedWidget {
  const DeviceProductSurfaceScope({
    super.key,
    required this.surface,
    required super.child,
  });

  final DeviceProductSurface surface;

  /// The active surface, or [DeviceProductSurface.conversation] when this
  /// subtree is not hosted by a product route (a focused harness or a page
  /// pumped on its own).
  static DeviceProductSurface of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DeviceProductSurfaceScope>()?.surface ??
      DeviceProductSurface.conversation;

  @override
  bool updateShouldNotify(DeviceProductSurfaceScope oldWidget) => oldWidget.surface != surface;
}
