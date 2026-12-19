import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/presentation/bloc/locale/locale_cubit.dart'
    show kSupportedLocales;
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_navigation.dart';
import 'package:sanad_client/features/settings/presentation/widgets/settings_pages/agent_restart_confirmation_dialog.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/pump_app.dart';

/// Issue 339 review 2: widget keys must never be derived from a localized label.
/// A locale switch renamed `nav_tile_general` to `nav_tile_عام`, breaking every
/// key-driven test and automation flow.
void main() {
  testWidgets('shows Cancel, red Force restart, then Restart', (tester) async {
    AgentRestartMode? selected;
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: kSupportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async {
              selected = await showDialog<AgentRestartMode>(
                context: context,
                builder: (_) => const AgentRestartConfirmationDialog(
                  deviceName: 'Remote Agent',
                ),
              );
            },
            child: const Text('Open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    final cancel = find.byKey(const Key('dialog_cancel_restart_button'));
    final force = find.byKey(const Key('dialog_force_restart_button'));
    final restart = find.byKey(const Key('dialog_confirm_restart_button'));
    expect(tester.getCenter(cancel).dx, lessThan(tester.getCenter(force).dx));
    expect(tester.getCenter(force).dx, lessThan(tester.getCenter(restart).dx));

    final context = tester.element(force);
    final button = tester.widget<FilledButton>(force);
    expect(
      button.style?.backgroundColor?.resolve(<WidgetState>{}),
      Theme.of(context).colorScheme.error,
    );
    expect(find.textContaining('may interrupt active work'), findsOneWidget);

    await tester.tap(force);
    await tester.pumpAndSettle();
    expect(selected, AgentRestartMode.force);
  });

  testWidgets('Privacy & Security holds the Secrets destination for a device', (tester) async {
    tester.view.physicalSize = const Size(420, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final selected = <SettingsDestination>[];
    final device = DeviceConfig(id: 'device-1', name: 'Laptop', isOnline: true);

    await pumpTestApp(
      tester,
      locale: const Locale('en'),
      child: SettingsNavigation(
        devices: const <DeviceConfig>[],
        activeDeviceId: device.id,
        selectedDevice: device,
        selectedDestination: SettingsDestination.privacySecurity,
        workspaces: const [],
        selectedWorkspaceId: null,
        showAllWorkspaces: false,
        onSelectPersonal: (_) {},
        onSelectDevice: (_) {},
        onSelectDeviceSection: selected.add,
        onSelectWorkspace: (_) {},
        onToggleWorkspaces: () {},
      ),
    );

    final l10n = await AppLocalizations.delegate.load(const Locale('en'));
    expect(find.text(l10n.privacyAndSecurity), findsOneWidget);
    expect(find.text(l10n.secrets), findsOneWidget);

    final tile = tester.widget<ListTile>(find.byKey(const Key('nav_tile_privacy_security')));
    expect(tile.selected, isTrue);

    await tester.tap(find.byKey(const Key('nav_tile_privacy_security')));
    expect(selected, [SettingsDestination.privacySecurity]);
  });

  test('the destination name is the route section token', () {
    // SettingsScreen maps an unknown `section` to a destination by name, so the
    // entry point stays at /settings?section=privacySecurity with no new route.
    expect(SettingsDestination.privacySecurity.name, 'privacySecurity');
  });

  testWidgets('a navigation tile key is its stable id in every locale', (
    tester,
  ) async {
    for (final locale in ['en', 'ar']) {
      final l10n = await AppLocalizations.delegate.load(Locale(locale));
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: NavigationTile(
              icon: Icons.tune,
              label: l10n.general,
              navKey: 'general',
              selected: false,
              onTap: () {},
            ),
          ),
        ),
      );

      // The key is the stable id in every locale; the visible label is the
      // localized one.
      expect(find.byKey(const Key('nav_tile_general')), findsOneWidget);
      expect(find.text(l10n.general), findsOneWidget);
    }
  });

  test('the settings navigation source never derives a key from a label', () {
    final source = File(
      'lib/features/settings/presentation/widgets/settings_navigation.dart',
    ).readAsStringSync();

    // The fallback that produced `nav_tile_عام` must not come back.
    expect(source.contains('label.toLowerCase()'), isFalse);
    expect(source.contains(r'nav_tile_$navKey'), isTrue);
    // The ids that automation relies on are literals, never translated labels.
    for (final id in [
      "'profile'",
      "'general'",
      "'sessions_devices'",
      "'privacy_security'",
    ]) {
      expect(source.contains('navKey: $id'), isTrue, reason: id);
    }
  });
}
