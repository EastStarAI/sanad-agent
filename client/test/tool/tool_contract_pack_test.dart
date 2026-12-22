import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('iOS declares photo-library add access and Android declares legacy gallery write', () {
    final infoPlist = File('ios/Runner/Info.plist').readAsStringSync().replaceAll('\r\n', '\n');
    expect(infoPlist, contains('<key>NSPhotoLibraryAddUsageDescription</key>'));
    expect(infoPlist, contains('Sanad saves images you download into your photo library'));
    expect(
      infoPlist,
      contains('<key>NSPhotoLibraryUsageDescription</key>'),
      reason: 'the existing attach picker permission stays declared',
    );

    final androidManifest = File('android/app/src/main/AndroidManifest.xml').readAsStringSync();
    expect(androidManifest, contains('android:name="android.permission.WRITE_EXTERNAL_STORAGE"'));
    expect(androidManifest, contains('android:maxSdkVersion="29"'));
    expect(androidManifest, isNot(contains('android:requestLegacyExternalStorage')));
  });

  test('desktop settings expose an explicit update check', () {
    final source = File(
      'lib/features/settings/presentation/widgets/settings_pages/general_page.dart',
    ).readAsStringSync();

    // Localization pass (Task 95) moved visible copy into AppLocalizations;
    // the contract now asserts the localized accessors plus desktop gating.
    expect(source, contains('if (AppPlatform.isDesktop)'));
    expect(
      source,
      contains('AppLocalizations.of(context)!.checkForUpdates'),
    );
    expect(source, contains('AppLocalizations.of(context)!.updatesAutoNote'));
    expect(source, contains('AppLocalizations.of(context)!.updatesLinuxNote'));
    expect(source, contains('AppLocalizations.of(context)!.currentVersion('));
  });

  test('bootstrap keeps required initialization stages in order', () {
    final source = File(
      'lib/core/bootstrap/app_bootstrap.dart',
    ).readAsStringSync();
    const orderedStages = [
      'WidgetsFlutterBinding.ensureInitialized()',
      'SharedPreferences.setPrefix(preferencesPrefix)',
      'initClientLogger()',
      'setupInspectorListener()',
      'ThemeCubit.getSavedTheme()',
      'WindowManagerService.initialize()',
      'registerWindowsScheme()',
      'configureDependencies(startupTrace: _trace)',
      'getIt<AppState>().ready',
      'getIt<ConversationCachePersistor>().hydrate()',
    ];

    var previousIndex = -1;
    for (final stage in orderedStages) {
      final index = source.indexOf(stage);
      expect(index, greaterThan(previousIndex), reason: 'Missing or reordered $stage');
      previousIndex = index;
    }
    expect(source, isNot(contains('FlutterError.onError')));
    expect(source, isNot(contains('PlatformDispatcher.instance.onError')));
  });

  test('wide and compact settings expose a stable back control key', () {
    const keyDeclaration = "key: const Key('settings_back_to_conversations_btn')";
    final compactSource = File(
      'lib/features/settings/presentation/screens/settings_screen.dart',
    ).readAsStringSync();
    final wideSource = File(
      'lib/features/settings/presentation/widgets/settings_navigation.dart',
    ).readAsStringSync();

    // Back resolves the account's eligible landing route instead of hard-coding
    // Home: a zero-device mobile account would otherwise be stranded on a
    // device-less composer it cannot leave (live iOS pass, defect D-1).
    const eligibleLandingAction =
        'onPressed: () => context.go(AccountLanding.forCurrentAccount(context))';
    const directHomeAction = 'onPressed: () => context.go(AppRoutes.home)';

    expect(compactSource, contains(keyDeclaration));
    expect(compactSource, contains(eligibleLandingAction));
    expect(compactSource, isNot(contains(directHomeAction)));
    expect(wideSource, contains(keyDeclaration));
    expect(wideSource, contains(eligibleLandingAction));
    expect(wideSource, isNot(contains(directHomeAction)));
  });

  test('the conversation header exposes a stable navigation-menu key', () {
    // Live acceptance drives in-app navigation by key; a tooltip label is not a
    // stable selector once the header is reused across layouts.
    final header = File(
      'lib/features/conversations/presentation/widgets/conversation_header_actions.dart',
    ).readAsStringSync();

    expect(header, contains("key: const Key('nav_menu_btn')"));
  });

  /// The Portal authorization page must always open in the platform's external
  /// browser. An in-app browser view / custom tab starts from its own website
  /// data, so an already signed-in user would have to recreate provider sign-in.
  test('Portal authorization opens only the external system browser', () {
    final authService = File(
      'lib/features/auth/infrastructure/auth_service.dart',
    ).readAsStringSync();

    expect(
      authService,
      isNot(contains('LaunchMode.inAppBrowserView')),
      reason:
          'Authorization must not run inside an in-app browser view or custom '
          'tab: it does not carry the user\'s saved provider sessions.',
    );

    final launcher = authService.substring(
      authService.indexOf('Future<bool> _launchPortalAuthorization'),
    );
    final body = launcher.substring(0, launcher.indexOf('\n}\n') + 3);

    expect(
      body,
      contains('if (kIsWeb)'),
      reason:
          'Web authorization keeps the popup owner and must not fall through '
          'to the native launcher.',
    );
    expect(
      body,
      contains('LaunchMode.externalApplication'),
      reason: 'Desktop and mobile authorization use the external browser.',
    );
  });
}
