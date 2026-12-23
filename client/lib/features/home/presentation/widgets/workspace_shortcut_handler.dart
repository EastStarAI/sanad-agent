import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/core/presentation/widgets/workspace_navigation_shortcuts.dart';

/// Intent definitions for desktop workspace navigation and actions.
/// Designed for extensible foundation as more workspace keyboard shortcuts are added.
class ToggleSidebarIntent extends Intent {
  const ToggleSidebarIntent();
}

class SearchIntent extends Intent {
  const SearchIntent();
}

/// Extensible handler for desktop shortcuts and hardware mouse navigation events.
class WorkspaceShortcutHandler extends StatelessWidget {
  final Widget child;
  final ConversationHistoryController? historyController;
  final VoidCallback? onToggleSidebar;
  final VoidCallback? onSearch;
  final ValueChanged<ConversationDestination?>? onNavigate;

  const WorkspaceShortcutHandler({
    super.key,
    required this.child,
    this.historyController,
    this.onToggleSidebar,
    this.onSearch,
    this.onNavigate,
  });

  void _handleBack() {
    if (historyController != null && historyController!.snapshot.canGoBack) {
      final dest = historyController!.goBack();
      onNavigate?.call(dest);
    }
  }

  void _handleForward() {
    if (historyController != null && historyController!.snapshot.canGoForward) {
      final dest = historyController!.goForward();
      onNavigate?.call(dest);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: <ShortcutActivator, Intent>{
        ...workspaceNavigationShortcuts,

        // Search: Cmd+F (macOS) / Ctrl+F (Windows/Linux)
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            const SearchIntent(),
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            const SearchIntent(),

        // Sidebar toggle: Cmd+B (macOS) / Ctrl+B (Windows/Linux)
        const SingleActivator(LogicalKeyboardKey.keyB, meta: true): const ToggleSidebarIntent(),
        const SingleActivator(LogicalKeyboardKey.keyB, control: true): const ToggleSidebarIntent(),
      },
      child: Actions(
        actions: <Type, Action<Intent>>{
          NavigateBackIntent: CallbackAction<NavigateBackIntent>(
            onInvoke: (_) => _handleBack(),
          ),
          NavigateForwardIntent: CallbackAction<NavigateForwardIntent>(
            onInvoke: (_) => _handleForward(),
          ),
          ToggleSidebarIntent: CallbackAction<ToggleSidebarIntent>(
            onInvoke: (_) => onToggleSidebar?.call(),
          ),
          SearchIntent: CallbackAction<SearchIntent>(
            onInvoke: (_) => onSearch?.call(),
          ),
        },
        child: Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: (event) {
            // Hardware mouse buttons 4 & 5 (Back and Forward)
            if ((event.buttons & kBackMouseButton) != 0) {
              _handleBack();
            } else if ((event.buttons & kForwardMouseButton) != 0) {
              _handleForward();
            }
          },
          child: Focus(
            autofocus: false,
            canRequestFocus: false,
            child: child,
          ),
        ),
      ),
    );
  }
}
