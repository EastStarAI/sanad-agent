import 'dart:async';

import 'package:flutter/foundation.dart' show debugPrint, kDebugMode;
import 'package:flutter/material.dart';
import 'package:interactive_keyboard_dismiss/interactive_keyboard_dismiss.dart';
import 'package:sanad_client/features/home/presentation/keyboard_dismiss_wiring.dart';

/// Owns the interactive keyboard dismissal wrapper for the Home shell.
///
/// The wrapper and its controller stay mounted with Home, and debug
/// diagnostics are emitted once per keyboard opening when the platform wrapper
/// is active. [HomeKeyboardDismissWiring] remains the eligibility owner.
class HomeKeyboardDismissHost extends StatefulWidget {
  final bool hasDeviceContent;
  final Widget child;

  const HomeKeyboardDismissHost({
    super.key,
    required this.hasDeviceContent,
    required this.child,
  });

  @override
  State<HomeKeyboardDismissHost> createState() => _HomeKeyboardDismissHostState();
}

class _HomeKeyboardDismissHostState extends State<HomeKeyboardDismissHost> {
  final InteractiveKeyboardDismissController _keyboardDismissController =
      InteractiveKeyboardDismissController();
  bool _loggedKeyboardDiagnostics = false;

  @override
  void initState() {
    super.initState();
    _keyboardDismissController.addListener(_logKeyboardDiagnostics);
  }

  @override
  void dispose() {
    _keyboardDismissController.removeListener(_logKeyboardDiagnostics);
    _keyboardDismissController.dispose();
    super.dispose();
  }

  void _logKeyboardDiagnostics() {
    if (!kDebugMode || !HomeKeyboardDismissWiring.isEnabled(hasDeviceContent: widget.hasDeviceContent)) {
      return;
    }
    final controller = _keyboardDismissController;
    if (controller.keyboardHeight <= 0) {
      _loggedKeyboardDiagnostics = false;
      return;
    }
    if (_loggedKeyboardDiagnostics) return;
    _loggedKeyboardDiagnostics = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(
        InteractiveKeyboardChannel.instance
            .diagnostics()
            .then((diagnostics) {
              debugPrint('interactive_keyboard_dismiss diagnostics: $diagnostics');
            })
            .catchError((Object error) {
              debugPrint('interactive_keyboard_dismiss diagnostics failed: $error');
            }),
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return InteractiveKeyboardDismiss(
      enabled: HomeKeyboardDismissWiring.isEnabled(hasDeviceContent: widget.hasDeviceContent),
      controller: _keyboardDismissController,
      child: widget.child,
    );
  }
}
