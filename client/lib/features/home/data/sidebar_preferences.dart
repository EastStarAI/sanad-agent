import 'package:shared_preferences/shared_preferences.dart';

/// Which shape the conversation list takes.
///
/// The two values are peer *groupings* of the same conversations, never two
/// competing lists: the workspace tree groups them by container, and the flat
/// view lists every conversation of the active device by recency. Each mode
/// renders a conversation exactly once.
enum SidebarViewMode {
  /// Workspaces then their conversations, plus the no-workspace group.
  workspaces,

  /// Every conversation of the active device, newest first.
  allConversations,
}

/// Persists application-level Home sidebar layout preferences.
class SidebarPreferences {
  static const String sidebarWidthKey = 'home_sidebar_width';
  static const String sidebarViewModeKey = 'home_sidebar_view_mode';

  final SharedPreferences _preferences;

  const SidebarPreferences(this._preferences);

  double? get sidebarWidth => _preferences.getDouble(sidebarWidthKey);

  Future<void> setSidebarWidth(double width) {
    return _preferences.setDouble(sidebarWidthKey, width);
  }

  /// The remembered list shape. Workspaces is the default so an existing user
  /// is never surprised by a flat list after an update.
  SidebarViewMode get sidebarViewMode =>
      _preferences.getString(sidebarViewModeKey) == 'allConversations'
      ? SidebarViewMode.allConversations
      : SidebarViewMode.workspaces;

  Future<void> setSidebarViewMode(SidebarViewMode mode) {
    return _preferences.setString(sidebarViewModeKey, mode.name);
  }
}
