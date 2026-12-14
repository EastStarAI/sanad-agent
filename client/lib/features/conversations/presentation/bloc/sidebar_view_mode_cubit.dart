import 'package:flutter_bloc/flutter_bloc.dart';

import '../../../home/data/sidebar_preferences.dart';

/// Owns the selected sidebar view mode and its persistence.
///
/// The mode is an application-level presentation preference, so it survives a
/// restart exactly like the sidebar width does, and it is not device state.
class SidebarViewModeCubit extends Cubit<SidebarViewMode> {
  final SidebarPreferences? _preferences;

  SidebarViewModeCubit({SidebarPreferences? preferences})
    : _preferences = preferences,
      super(preferences?.sidebarViewMode ?? SidebarViewMode.workspaces);

  Future<void> select(SidebarViewMode mode) async {
    if (state == mode) return;
    emit(mode);
    await _preferences?.setSidebarViewMode(mode);
  }

  Future<void> toggle() => select(
    state == SidebarViewMode.workspaces
        ? SidebarViewMode.allConversations
        : SidebarViewMode.workspaces,
  );
}
