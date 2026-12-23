import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/infrastructure/platform/window_manager_service.dart';

void main() {
  test('desktop window minimum supports short desktop work areas', () {
    expect(WindowManagerService.minimumWindowSize, const Size(450, 600));
  });

  test('compact window retains its preferred phone-height viewport', () {
    expect(WindowManagerService.compactWindowSize, const Size(450, 900));
  });

  test('isCompactWidth determines compact mode strictly by width', () {
    expect(WindowManagerService.isCompactWidth(450), isTrue);
    expect(WindowManagerService.isCompactWidth(451), isTrue);
    expect(WindowManagerService.isCompactWidth(400), isTrue);
    expect(WindowManagerService.isCompactWidth(452), isFalse);
    expect(WindowManagerService.isCompactWidth(1400), isFalse);
  });

  test('default window size prefers 1400 x 900 layout', () {
    expect(WindowManagerService.defaultWindowSize, const Size(1400, 900));
  });

  test('a driver build on macOS never raises the window at startup', () {
    expect(
      shouldActivateWindowAtStartup(activationAllowed: false, isMacOS: true),
      isFalse,
    );
    expect(
      shouldActivateWindowAtStartup(activationAllowed: true, isMacOS: true),
      isTrue,
    );
    // Other desktops need show() to make the window visible.
    expect(
      shouldActivateWindowAtStartup(activationAllowed: false, isMacOS: false),
      isTrue,
    );
  });

  test('compact bounds preserve the current origin without a saved position', () {
    final bounds = WindowManagerService.compactBoundsFor(
      const Rect.fromLTWH(120, 80, 1400, 900),
    );

    expect(bounds.left, 120);
    expect(bounds.top, 80);
    expect(bounds.size, const Size(450, 900));
  });

  test('compact bounds restore the independently saved compact position', () {
    final bounds = WindowManagerService.compactBoundsFor(
      const Rect.fromLTWH(120, 80, 1400, 900),
      savedPosition: const Offset(680, 110),
    );

    expect(bounds.topLeft, const Offset(680, 110));
    expect(bounds.size, WindowManagerService.compactWindowSize);
  });

  test('restore bounds preserves previous bounds when at least default window size', () {
    const previous = Rect.fromLTWH(100, 50, 1600, 900);
    final restored = WindowManagerService.restoreBoundsFor(previous);

    expect(restored, previous);
  });

  test('restore bounds falls back to default window size when previous bounds are smaller than default size', () {
    const smallBounds = Rect.fromLTWH(100, 50, 450, 900);
    final restored = WindowManagerService.restoreBoundsFor(smallBounds);

    expect(restored.left, 100);
    expect(restored.top, 50);
    expect(restored.size, WindowManagerService.defaultWindowSize);

    const smallerBounds = Rect.fromLTWH(200, 150, 1200, 750);
    final restoredSmaller = WindowManagerService.restoreBoundsFor(smallerBounds);

    expect(restoredSmaller.left, 200);
    expect(restoredSmaller.top, 150);
    expect(restoredSmaller.size, WindowManagerService.defaultWindowSize);
  });

  test('restore bounds falls back to default window size and current origin when previous bounds are null', () {
    const current = Rect.fromLTWH(80, 40, 450, 900);
    final restored = WindowManagerService.restoreBoundsFor(null, currentBounds: current);

    expect(restored.left, 80);
    expect(restored.top, 40);
    expect(restored.size, WindowManagerService.defaultWindowSize);
  });

  test('restore bounds uses the independently saved expanded position after restart', () {
    final restored = WindowManagerService.restoreBoundsFor(
      null,
      currentBounds: const Rect.fromLTWH(80, 40, 450, 900),
      savedPosition: const Offset(40, 220),
    );

    expect(restored.topLeft, const Offset(40, 220));
    expect(restored.size, WindowManagerService.defaultWindowSize);
  });

  test('window state declares separate compact and expanded position keys and compact height key', () {
    final service = File(
      'lib/infrastructure/platform/window_manager_service.dart',
    ).readAsStringSync();

    expect(service, contains("'window_compact_x'"));
    expect(service, contains("'window_compact_y'"));
    expect(service, contains("'window_compact_height'"));
    expect(service, contains("'window_expanded_x'"));
    expect(service, contains("'window_expanded_y'"));
  });

  test('clampToDisplay preserves preferred dimensions on large displays', () {
    const largeDisplay = Size(1920, 1080);
    final clampedDefault = WindowManagerService.clampToDisplay(
      WindowManagerService.defaultWindowSize,
      displayLogicalSize: largeDisplay,
    );
    expect(clampedDefault, WindowManagerService.defaultWindowSize);

    final clampedCompact = WindowManagerService.clampToDisplay(
      WindowManagerService.compactWindowSize,
      displayLogicalSize: largeDisplay,
    );
    expect(clampedCompact, WindowManagerService.compactWindowSize);
  });

  test('clampToDisplay clamps height on small or high-DPI displays without going below minimum', () {
    // Standard 1080p laptop at 125% scaling (logical: 1536 x 864)
    const scaled1080pDisplay = Size(1536, 864);
    final clamped = WindowManagerService.clampToDisplay(
      WindowManagerService.defaultWindowSize,
      displayLogicalSize: scaled1080pDisplay,
    );
    // Height must be clamped to 864 - 64 = 800
    expect(clamped.height, 800);
    expect(clamped.width, 1400);

    // Very small display (768p with taskbar)
    const small768pDisplay = Size(1366, 768);
    final clamped768 = WindowManagerService.clampToDisplay(
      WindowManagerService.defaultWindowSize,
      displayLogicalSize: small768pDisplay,
    );
    expect(clamped768.height, 704);
    expect(clamped768.width, 1334);
  });

  test('compactBoundsFor clamps height to display while preserving exact compact width 450', () {
    const scaled1080pDisplay = Size(1536, 864);
    final bounds = WindowManagerService.compactBoundsFor(
      const Rect.fromLTWH(120, 80, 1400, 900),
      displayLogicalSize: scaled1080pDisplay,
    );

    expect(bounds.width, 450);
    expect(bounds.height, 800);
  });

  test('compactBoundsFor respects saved compact height when provided', () {
    final bounds = WindowManagerService.compactBoundsFor(
      const Rect.fromLTWH(120, 80, 1400, 900),
      preferredHeight: 750,
    );

    expect(bounds.width, 450);
    expect(bounds.height, 750);
  });

  test('compact desktop menu drawer requires explicit click and disables hover opening', () {
    final homeScreen = File(
      'lib/features/home/presentation/screens/home_screen.dart',
    ).readAsStringSync();
    final drawer = File(
      'lib/features/home/presentation/widgets/sidebar_drawer.dart',
    ).readAsStringSync();

    // The compact drawer moved into its own library so the home screen stays
    // inside the Client size ratchet while it hosts device surfaces (Task 139).
    expect(homeScreen, contains('SidebarDrawer'));
    expect(drawer, contains('class SidebarDrawer'));
    for (final source in [homeScreen, drawer]) {
      expect(source, isNot(contains('_onCompactMenuButtonEnter')));
      expect(source, isNot(contains('Key(\'compact_sidebar_hover_region\')')));
    }
  });

  test('custom caption tracks maximize and full-screen lifecycle events', () {
    final service = File(
      'lib/infrastructure/platform/window_manager_service.dart',
    ).readAsStringSync();
    final titleBar = File(
      'lib/shared/widgets/app_window_title_bar.dart',
    ).readAsStringSync();

    expect(service, contains('maximizedOrFullScreenListenable'));
    expect(service, contains('void onWindowMaximize()'));
    expect(service, contains('void onWindowUnmaximize()'));
    expect(service, contains('void onWindowEnterFullScreen()'));
    expect(service, contains('void onWindowLeaveFullScreen()'));
    expect(titleBar, contains('ValueListenableBuilder<bool>'));
    expect(titleBar, contains('WindowCaptionButton.unmaximize'));
    expect(titleBar, contains('WindowManagerService.toggleMaximized'));
  });

  test('macOS deployment disables Impeller while the upstream crash remains unresolved', () {
    final infoPlist = File('macos/Runner/Info.plist').readAsStringSync();

    final releaseScript = File(
      'release/macos/build_macos_dmg.sh',
    ).readAsStringSync();

    expect(
      infoPlist.replaceAll('\r\n', '\n'),
      contains('<key>FLTEnableImpeller</key>\n\t<false/>'),
    );
    expect(releaseScript, contains("-c 'Print :FLTEnableImpeller'"));
    expect(releaseScript, contains(r'if [ "$IMPELLER_SETTING" != "false" ]'));
  });

  test('macOS runner keeps the app alive in the background and forwards reopen requests', () {
    final appDelegate = File('macos/Runner/AppDelegate.swift').readAsStringSync();

    // Flutter's template terminates the whole app as soon as the last window
    // closes, which silently discards the tray icon on macOS only.
    expect(appDelegate, contains('applicationShouldTerminateAfterLastWindowClosed'));
    expect(
      appDelegate,
      isNot(matches(RegExp(r'applicationShouldTerminateAfterLastWindowClosed[\s\S]{0,200}return true'))),
    );

    // A Dock-icon click, Finder open, or Spotlight launch must restore the window
    // through the Dart window owner, because AppKit cannot un-hide the window.
    expect(appDelegate, contains('applicationShouldHandleReopen'));
    expect(appDelegate, contains('com.eaststarai.sanad/windowLifecycle'));
    expect(appDelegate, contains('reopenRequested'));
  });

  test('window service registers the reopen channel on every desktop platform', () {
    final service = File(
      'lib/infrastructure/platform/window_manager_service.dart',
    ).readAsStringSync();
    expect(
      service,
      isNot(contains('if (AppPlatform.isMacOS) {\n      _registerReopenChannel();\n    }')),
    );
    expect(service, contains('_registerReopenChannel();'));
  });

  test('windows runner guards single instance before creating a window and forwards reopen', () {
    final mainCpp = File('windows/runner/main.cpp').readAsStringSync();
    final flutterWindow = File('windows/runner/flutter_window.cpp').readAsStringSync();
    final helperFile = File('windows/runner/single_instance.cpp');
    expect(helperFile.existsSync(), isTrue);
    final helper = helperFile.readAsStringSync();
    expect(helper, contains('CreateMutexW'));
    expect(helper, contains('ERROR_ALREADY_EXISTS'));
    expect(helper, contains('AllowSetForegroundWindow'));
    expect(helper, contains('RegisterWindowMessageW'));
    expect(flutterWindow, contains('com.eaststarai.sanad/windowLifecycle'));
    expect(flutterWindow, contains('reopenRequested'));
    expect(mainCpp, contains('single_instance'));
    expect(mainCpp.indexOf('single_instance'), lessThan(mainCpp.indexOf('FlutterWindow window')));
  });

  test('linux runner guards a single instance per executable path and forwards reopen', () {
    final myApplication = File('linux/runner/my_application.cc').readAsStringSync();

    // GApplication's own D-Bus uniqueness is the guard; the template opt-out
    // that let every launch register as an anonymous primary is gone.
    expect(myApplication, isNot(contains('G_APPLICATION_NON_UNIQUE')));
    expect(myApplication, contains('G_APPLICATION_DEFAULT_FLAGS'));

    // The application id is derived from the resolved executable path, so
    // launches of one binary dedupe while worktree, debug, and installed
    // Clients stay independent, matching the Windows per-path mutex.
    expect(myApplication, contains('/proc/self/exe'));
    expect(myApplication, contains('realpath'));
    expect(myApplication, contains('com.eaststarai.sanad.a'));

    // Desktop identity still maps to the .desktop file: GDK derives X11
    // WM_CLASS and the Wayland app_id from g_set_prgname.
    expect(myApplication, contains('g_set_prgname(APPLICATION_ID)'));
    expect(myApplication, isNot(contains('gdk_set_program_class')));

    // activate either creates the first window or forwards the reopen request
    // to the Dart window owner; it must never create a second window.
    expect(myApplication, contains('com.eaststarai.sanad/windowLifecycle'));
    expect(myApplication, contains('reopenRequested'));
    expect(myApplication, contains('fl_method_channel_invoke_method'));
    // Scope the ordering check to activate() itself: the destroy handler also
    // names self->lifecycle_channel, so a whole-file search would still pass
    // if the reopen branch moved after window creation.
    final activateStart = myApplication.indexOf(
      'static void my_application_activate(GApplication* application) {',
    );
    expect(activateStart, greaterThanOrEqualTo(0));
    final activateEnd = myApplication.indexOf('\n}\n', activateStart);
    expect(activateEnd, greaterThan(activateStart));
    final activateBody = myApplication.substring(activateStart, activateEnd);
    final windowCreation = activateBody.indexOf('gtk_application_window_new');
    final reopenCheck = activateBody.indexOf('self->lifecycle_channel');
    expect(windowCreation, greaterThanOrEqualTo(0));
    expect(reopenCheck, greaterThanOrEqualTo(0));
    expect(
      reopenCheck,
      lessThan(windowCreation),
      reason: 'the existing-window reopen path must run before window creation',
    );
  });

  test('window service forwards desktop reopen requests to the lifecycle owner', () {
    final service = File(
      'lib/infrastructure/platform/window_manager_service.dart',
    ).readAsStringSync();
    final bootstrap = File('lib/core/bootstrap/app_bootstrap.dart').readAsStringSync();
    final lifecycle = File(
      'lib/infrastructure/platform/desktop_lifecycle_manager.dart',
    ).readAsStringSync();

    expect(
      service,
      contains("windowLifecycleChannelName = 'com.eaststarai.sanad/windowLifecycle'"),
    );
    expect(service, contains('static void setReopenRequestHandler'));
    expect(
      bootstrap,
      contains('setReopenRequestHandler(() => lifecycle.handleReopenRequest())'),
    );
    expect(
      bootstrap,
      contains('setCloseRequestHandler(() => lifecycle.handleWindowClose())'),
    );
    expect(lifecycle, contains('Future<void> handleReopenRequest()'));
  });

  test('supported native runners enforce the same minimum dimensions', () {
    final macOS = File('macos/Runner/MainFlutterWindow.swift').readAsStringSync();
    final windows = File('windows/runner/win32_window.cpp').readAsStringSync();
    final linux = File('linux/runner/my_application.cc').readAsStringSync();

    expect(macOS, contains('let minimumWidth: CGFloat = 450'));
    expect(macOS, contains('let minimumHeight: CGFloat = 600'));
    expect(macOS, contains(': 900, minimumHeight)'));
    expect(macOS, contains('self.contentMinSize = NSSize'));

    expect(windows, contains('constexpr int kMinimumWindowWidth = 450'));
    expect(windows, contains('constexpr int kMinimumWindowHeight = 600'));
    expect(windows, contains('case WM_GETMINMAXINFO'));

    expect(linux, contains('constexpr int kMinimumWindowWidth = 450'));
    expect(linux, contains('constexpr int kMinimumWindowHeight = 600'));
    expect(linux, contains('gtk_window_set_default_size(window, 1400, 900)'));
    expect(linux, contains('gtk_widget_set_size_request'));
  });
}
