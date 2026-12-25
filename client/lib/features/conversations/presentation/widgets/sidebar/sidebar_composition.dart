/// Composition contract for the device workspace sidebar (Plan 32c Gate C0).
///
/// Gate C0 fixes the responsive composition and ownership boundaries before
/// detailed styling. The sidebar is split into independently-rebuilding slices
/// so a single conversation row update never rebuilds the entire workspace
/// tree. Each slice reads only the state it needs from its bloc/cubit.
///
/// Composition tree:
/// ```
/// DeviceWorkspaceSidebar (shell, responsive layout, chrome)
///  ├─ SidebarDeviceHeaderBar          (device selector, settings)
///  ├─ SidebarWorkspacesSection        (Workspaces heading + create-workspace intent)
///  │   └─ SidebarWorkspaceGroupTile   (one per workspace, expansion + lazy fetch)
///  │       └─ SidebarConversationRow  (one per session in that workspace)
///  ├─ SidebarUnscopedConversationsSection (Conversations heading)
///  │   └─ SidebarConversationRow      (one per unscoped session)
///  └─ UserProfileTile                 (account)
/// ```
///
/// All slices are stateless/presentational. State comes exclusively from
/// [SessionSidebarCubit] + `ConversationCacheRepository`. No slice owns a
/// cache map, cursor, or draft.
library;

import 'package:flutter/material.dart';
import '../../../../../utils/app_platform.dart';

/// Responsive breakpoints shared by sidebar composition (Plan 32c §الاستجابة).
class SidebarBreakpoints {
  SidebarBreakpoints._();

  /// Below this width the sidebar becomes a drawer that closes after
  /// selecting a session. At/above it the sidebar is a fixed column.
  static const double tablet = 900;

  /// Default fixed sidebar width on desktop.
  static const double desktopWidth = 300;

  /// Drawer width on compact layouts, expressed as a fraction of viewport width.
  static const double drawerWidthFactor = 0.8;

  /// Resizable sidebar bounds (kept consistent with ConversationWorkspaceLayout).
  static const double minWidth = 220;
  static const double maxWidth = 420;

  /// Reserved top space on macOS for native traffic-light buttons.
  static const double macOSTrafficLightsHeight = 28;

  /// Extra separation below the traffic lights for a compact drawer.
  static const double macOSDrawerTopGap = 4;

  /// Leading title-bar space reserved for the native macOS traffic lights.
  static const double macOSTrafficLightsLeadingInset = 88;

  /// Trailing breathing room between full-width chrome and the physical window
  /// edge on macOS.
  static const double macOSWindowEdgeInset = 12;

  /// The physical edge inset of a top-row control anchored at a window edge.
  /// The side that holds the native macOS window buttons reserves the
  /// traffic-light space; the opposite edge keeps a plain breathing room.
  static double topRowTrafficLightInset(bool isMacOS) => isMacOS ? macOSTrafficLightsLeadingInset : 8;

  /// The physical edge inset on the side without window buttons.
  static const double topRowPlainInset = 16;

  /// The top inset of a top-row control.
  static double topRowTopInset(bool isMacOS) => isMacOS ? 12 : 8;

  /// Target and glyph size of a top-row control (the sidebar's buttons and
  /// the right panel toggle that follows them).
  static const double topRowButtonSize = 24;
  static const double topRowIconSize = 16;

  /// The vertical centre of the top row. The sidebar's buttons, the fixed
  /// right panel toggle, and the docked tab strip all align to it, so each
  /// surface derives its own height or inset from this one value.
  static double topRowCenter(bool isMacOS) => topRowTopInset(isMacOS) + topRowButtonSize / 2;

  /// Optical vertical alignment with the native macOS traffic lights.
  static const double macOSHeaderActionsVerticalOffset = 2;

  /// The maximum width of the conversation body (chat list, input composer, and app bar).
  static const double maxConversationWidth = 780;

  /// Returns true if the screen is narrow enough or the platform is mobile
  /// so that the UI should switch to a compact layout.
  static bool isCompact(BuildContext context) {
    return AppPlatform.isMobile || MediaQuery.sizeOf(context).width < 600;
  }
}
