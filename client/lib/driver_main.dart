// ignore: depend_on_referenced_packages
import 'package:flutter_driver/driver_extension.dart';
import 'package:flutter/widgets.dart';
import 'package:sanad_client/main.dart' as app;

import 'dart:developer' as developer;
import 'dart:async';
import 'dart:convert';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/driver/attachment_driver_extension.dart';
import 'package:sanad_client/driver/dictation_driver_extensions.dart';
import 'package:sanad_client/driver/drag_extension.dart';
import 'package:sanad_client/driver/frame_stats_extension.dart';
import 'package:sanad_client/driver/inspect_ui_extension.dart';
import 'package:sanad_client/driver/interaction_extensions.dart';
import 'package:sanad_client/driver/key_press_extension.dart';
import 'package:sanad_client/driver/window_resize_extension.dart';
import 'package:sanad_client/features/auth/infrastructure/auth_service.dart';
import 'package:sanad_client/infrastructure/platform/window_manager_service.dart';

/// Registers the authentication challenge retrieval service extension (`ext.sanad_client.auth_url`).
void registerAuthUrlExtension() {
  developer.registerExtension('ext.sanad_client.auth_url', (
    method,
    parameters,
  ) async {
    if (!getIt.isRegistered<AuthService>()) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': 'Authentication service is not ready'}),
      );
    }

    final challenge = getIt<AuthService>().loginChallenge;
    if (challenge == null) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({'error': 'No active authentication challenge'}),
      );
    }

    final authUri = Uri.tryParse(challenge.authUrl);
    if (authUri == null || (authUri.scheme != 'http' && authUri.scheme != 'https') || authUri.host.isEmpty) {
      return developer.ServiceExtensionResponse.error(
        developer.ServiceExtensionResponse.extensionError,
        json.encode({
          'error': 'Active authentication challenge URL is invalid',
        }),
      );
    }

    return developer.ServiceExtensionResponse.result(
      json.encode({'status': 'ok', 'auth_url': challenge.authUrl}),
    );
  });
}

/// Keeps the driver drawing and answering while macOS reports its window
/// hidden.
///
/// A covered window, another Space, or another app in front makes the engine
/// send [AppLifecycleState.hidden], and [SchedulerBinding] then disables frame
/// scheduling. The application still observes that real state (presence and
/// notifications depend on it), but pending work stops:
/// [SchedulerBinding.endOfFrame] never completes and a UI action hangs. While
/// hidden, this observer pumps a forced frame on a short timer; once the app is
/// visible the scheduler owns frames again and the timer stops.
class DriverHiddenFrameKeeper with WidgetsBindingObserver {
  DriverHiddenFrameKeeper(
    this._binding, {
    this.interval = defaultInterval,
    void Function()? scheduleForcedFrame,
  }) : _scheduleForcedFrame = scheduleForcedFrame ?? (() => _binding.scheduleForcedFrame()) {
    _binding.addObserver(this);
    _sync(_binding.lifecycleState);
  }

  /// Forced-frame cadence while hidden: enough for a driver action's
  /// verification window, far below continuous animation.
  static const Duration defaultInterval = Duration(milliseconds: 250);

  final WidgetsBinding _binding;
  final Duration interval;
  final void Function() _scheduleForcedFrame;
  Timer? _timer;

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _sync(state);

  void _sync(AppLifecycleState? state) {
    final hidden =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused || state == AppLifecycleState.detached;
    if (!hidden) {
      _timer?.cancel();
      _timer = null;
      return;
    }
    _timer ??= Timer.periodic(interval, (_) {
      if (_binding.framesEnabled) {
        _timer?.cancel();
        _timer = null;
        return;
      }
      _scheduleForcedFrame();
    });
  }

  /// Stops pumping and observing. The app-scoped keeper lives until exit.
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _binding.removeObserver(this);
  }
}

/// Installs the driver build's single binding, the Flutter Driver extension,
/// and the hidden-window frame keeper.
///
/// [enableFlutterDriverExtension] creates the binding itself, so this is the
/// first binding call in the process; anything creating a binding before it
/// would leave the driver dead with "Binding is already initialized".
WidgetsBinding startDriverBinding() {
  enableFlutterDriverExtension(enableTextEntryEmulation: false);
  DriverHiddenFrameKeeper(WidgetsBinding.instance);
  return WidgetsBinding.instance;
}

void main() {
  startDriverBinding();
  // A hot restart re-runs startup; the driver must never raise the window.
  WindowManagerService.activateWindowAtStartup = false;

  // Install the dictation capture seam before the app builds its providers: a
  // cubit captures its capture instance, so a later swap could never reach it.
  // Production `main.dart` never calls this, so the real microphone stays the
  // default for every real user.
  installDriverDictationCapture();

  // Register development service extensions in documented order:
  // 1. ext.sanad_client.auth_url
  // 2. ext.sanad_client.inspect_ui
  // 3. ext.sanad_client.enter_text
  // 4. ext.sanad_client.scroll
  // 5. ext.sanad_client.tap
  // 6. ext.sanad_client.reveal
  // 7. ext.sanad_client.hover
  // 8. ext.sanad_client.press_key
  // 9. ext.sanad_client.drag
  // 10. ext.sanad_client.resize_window
  // 11. ext.sanad_client.attach
  // 12. the dictation capture/probe/control group
  // 13. ext.sanad_client.frame_stats
  registerAuthUrlExtension();
  registerInspectUiExtension();
  registerEnterTextExtension();
  registerScrollExtension();
  registerTapExtension();
  registerRevealExtension();
  registerHoverExtension();
  registerPressKeyExtension();
  registerDragExtension();
  registerWindowResizeExtension();
  registerAttachExtension();
  registerDictationDriverExtensions();
  registerFrameStatsExtension();

  app.main();
}
