import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Intent for the shared Back shortcut.
class NavigateBackIntent extends Intent {
  const NavigateBackIntent();
}

/// Intent for the shared Forward shortcut.
class NavigateForwardIntent extends Intent {
  const NavigateForwardIntent();
}

/// Desktop back/forward activators shared by every surface that supports
/// workspace-style navigation.
///
/// One owner so a page such as Settings reuses the exact shortcut the workspace
/// already has instead of inventing a second one.
const Map<ShortcutActivator, Intent> workspaceNavigationShortcuts =
    <ShortcutActivator, Intent>{
      // Navigation: Cmd+[ (macOS) / Alt+Left (Windows/Linux) for Back
      SingleActivator(LogicalKeyboardKey.bracketLeft, meta: true):
          NavigateBackIntent(),
      SingleActivator(LogicalKeyboardKey.arrowLeft, alt: true):
          NavigateBackIntent(),

      // Navigation: Cmd+] (macOS) / Alt+Right (Windows/Linux) for Forward
      SingleActivator(LogicalKeyboardKey.bracketRight, meta: true):
          NavigateForwardIntent(),
      SingleActivator(LogicalKeyboardKey.arrowRight, alt: true):
          NavigateForwardIntent(),
    };

/// Wraps a surface with the shared back/forward shortcuts.
///
/// Used by a page that is not inside the conversation workspace handler but
/// still has to answer the same keys, such as Settings.
class WorkspaceNavigationShortcuts extends StatelessWidget {
  const WorkspaceNavigationShortcuts({
    super.key,
    required this.child,
    this.onBack,
    this.onForward,
  });

  final Widget child;
  final VoidCallback? onBack;
  final VoidCallback? onForward;

  @override
  Widget build(BuildContext context) {
    return Shortcuts(
      shortcuts: workspaceNavigationShortcuts,
      child: Actions(
        actions: <Type, Action<Intent>>{
          NavigateBackIntent: CallbackAction<NavigateBackIntent>(
            onInvoke: (_) {
              onBack?.call();
              return null;
            },
          ),
          NavigateForwardIntent: CallbackAction<NavigateForwardIntent>(
            onInvoke: (_) {
              onForward?.call();
              return null;
            },
          ),
        },
        child: child,
      ),
    );
  }
}
