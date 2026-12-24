import 'package:flutter/widgets.dart';
import 'package:go_router/go_router.dart';

import 'app_routes.dart';
import 'conversation_destination.dart';
import 'navigation_history_controller.dart';

/// Reports whether the route an automatic decision was made for is still the
/// current one.
typedef RouteOwner = bool Function();

/// Whether the router still presents the typed destination a decision was
/// made for.
///
/// An automatic decision belongs to its typed destination: once the router
/// presents another one (a notification tap, a link, the tray), the decision
/// writes nothing - no route, no selected session, no history entry. `null`
/// is the destination-less Home route.
class ConversationRouteOwnership {
  ConversationRouteOwnership._();

  static bool owns(BuildContext context, ConversationDestination? expected) {
    final uri = GoRouter.maybeOf(context)?.routeInformationProvider.value.uri;
    // Home embedded without a router (a widget harness) has no route to lose.
    if (uri == null) return true;
    if (expected == null) return uri.path == AppRoutes.home;
    final segments = uri.pathSegments;
    if (segments.length < 2 || segments.first != 'conversations') return false;
    // Typed identity, not the path alone: two New Conversation routes with
    // different workspaces are different destinations.
    return ConversationDestination.fromRouteParams(
          deviceId: segments[1],
          sessionId: segments.length > 2 ? segments[2] : null,
          queryParameters: uri.queryParameters,
        ) ==
        expected;
  }

  /// Whether the router still presents [location].
  ///
  /// An automatic decision belongs to the location it was made for: if the
  /// router moved while the decision was being resolved (a notification tap, a
  /// link, the tray), the decision writes nothing.
  static bool ownsLocation(BuildContext context, Uri location) =>
      GoRouter.maybeOf(context)?.routeInformationProvider.value.uri == location;

  /// Whether the typed navigation history still presents [expected].
  ///
  /// The submission path owns no [BuildContext]; its history is the typed
  /// record of the destination the router was moved to.
  static bool ownsHistory(
    ConversationHistoryController history,
    ConversationDestination? expected,
  ) => history.snapshot.current == expected;
}
