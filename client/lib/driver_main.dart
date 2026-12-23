// ignore: depend_on_referenced_packages
import 'package:flutter_driver/driver_extension.dart';
import 'package:flutter/widgets.dart';
import 'package:sanad_client/main.dart' as app;

import 'dart:developer' as developer;
import 'dart:convert';

import 'package:sanad_client/core/di/injection.dart';
import 'package:sanad_client/driver/attachment_driver_extension.dart';
import 'package:sanad_client/driver/dictation_driver_extensions.dart';
import 'package:sanad_client/driver/frame_stats_extension.dart';
import 'package:sanad_client/driver/inspect_ui_extension.dart';
import 'package:sanad_client/driver/interaction_extensions.dart';
import 'package:sanad_client/driver/key_press_extension.dart';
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

/// Keeps the driver scheduling frames while macOS reports its window hidden.
///
/// A covered window, another Space, or another app in front makes the engine
/// send [AppLifecycleState.hidden], and [SchedulerBinding] then disables frame
/// scheduling. A disabled scheduler never completes
/// [SchedulerBinding.endOfFrame], which hangs every UI action that settles a
/// frame. The application still observes the real lifecycle state, so presence
/// and notification behavior stay exactly what the system reports; only frame
/// scheduling ignores it.
class DriverWidgetsBinding extends WidgetsFlutterBinding {
  @override
  bool get framesEnabled => true;
}

void main() {
  DriverWidgetsBinding();
  // A hot restart re-runs startup; the driver must never raise the window.
  WindowManagerService.activateWindowAtStartup = false;

  // Enable integration testing with the Flutter Driver extension.
  enableFlutterDriverExtension(enableTextEntryEmulation: false);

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
  // 9. ext.sanad_client.attach
  // 10. the dictation capture/probe/control group
  // 11. ext.sanad_client.frame_stats
  registerAuthUrlExtension();
  registerInspectUiExtension();
  registerEnterTextExtension();
  registerScrollExtension();
  registerTapExtension();
  registerRevealExtension();
  registerHoverExtension();
  registerPressKeyExtension();
  registerAttachExtension();
  registerDictationDriverExtensions();
  registerFrameStatsExtension();

  app.main();
}
