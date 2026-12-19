import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/devices/data/device_preferences_repository_impl.dart';
import 'package:sanad_client/features/home/data/sidebar_preferences.dart';
import 'package:sanad_client/features/home/presentation/widgets/status_bar.dart';
import 'package:sanad_client/features/home/presentation/widgets/workspace_shortcut_handler.dart';
import 'package:sanad_client/infrastructure/local_tools/secure_sanad_home_writer.dart';
import 'package:sanad_client/infrastructure/platform/tray_manager_backend.dart';
import 'package:sanad_client/infrastructure/platform/tray_manager_backend_unsupported.dart'
    as unsupported;
import 'package:sanad_client/infrastructure/platform/tray_menu_descriptor.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('stores and restores the sidebar width', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final sidebarPreferences = SidebarPreferences(preferences);

    await sidebarPreferences.setSidebarWidth(360);

    expect(sidebarPreferences.sidebarWidth, 360);
    expect(preferences.getDouble(SidebarPreferences.sidebarWidthKey), 360);
  });

  test('ignores unrelated preference keys', () async {
    SharedPreferences.setMockInitialValues({'unrelated_width': 360});
    final sidebarPreferences = SidebarPreferences(
      await SharedPreferences.getInstance(),
    );

    expect(sidebarPreferences.sidebarWidth, isNull);
  });

  testWidgets('handles mouse back and forward hardware buttons', (tester) async {
    final controller = ConversationHistoryController();
    controller.navigateTo(const ConversationDestination.newConversation(deviceId: 'd1'));
    controller.navigateTo(const ConversationDestination.newConversation(deviceId: 'd2'));

    ConversationDestination? navigatedTo;
    bool sidebarToggled = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspaceShortcutHandler(
            historyController: controller,
            onToggleSidebar: () => sidebarToggled = true,
            onNavigate: (dest) => navigatedTo = dest,
            child: const Center(child: Text('Workspace')),
          ),
        ),
      ),
    );

    expect(controller.snapshot.canGoBack, isTrue);

    // Simulate mouse button 4 (kBackMouseButton)
    final center = tester.getCenter(find.text('Workspace'));
    final gesture = await tester.startGesture(center, buttons: kBackMouseButton, kind: PointerDeviceKind.mouse);
    await gesture.up();
    await tester.pumpAndSettle();

    expect(navigatedTo, isNotNull);
    expect(controller.snapshot.canGoForward, isTrue);

    // Simulate mouse button 5 (kForwardMouseButton)
    final gestureForward = await tester.startGesture(center, buttons: kForwardMouseButton, kind: PointerDeviceKind.mouse);
    await gestureForward.up();
    await tester.pumpAndSettle();

    expect(navigatedTo, isNotNull);
    expect(sidebarToggled, isFalse);

    controller.dispose();
  });

  testWidgets('shows a readable worktree label and full branch tooltip', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomLeft,
            child: WorktreeRuntimeBadge(
              worktreeName: 'sanad-dev-worktree-runtime',
              branch: 'codex/sanad-dev-worktree-runtime',
              foregroundColor: Colors.black,
            ),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('worktree_runtime_badge')), findsOneWidget);
    expect(find.text('sanad-dev-worktree-runtime'), findsOneWidget);

    final tooltip = tester.widget<Tooltip>(find.byType(Tooltip));
    expect(
      tooltip.message,
      'Isolated worktree: sanad-dev-worktree-runtime\n'
      'Branch: codex/sanad-dev-worktree-runtime',
    );
  });

  testWidgets('keeps long worktree names within the available width', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: SizedBox(
          width: 120,
          child: WorktreeRuntimeBadge(
            worktreeName: 'a-very-long-worktree-name-that-must-not-overflow',
            branch: 'codex/long-worktree',
            foregroundColor: Colors.black,
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final label = tester.widget<Text>(
      find.text('a-very-long-worktree-name-that-must-not-overflow'),
    );
    expect(label.overflow, TextOverflow.ellipsis);
  });

  test('provider route uses stable device-scoped keys', () async {
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final repository = DevicePreferencesRepositoryImpl(preferences);

    await repository.setLastProvider('device-1', 'provider-new');
    await repository.setLastModel('device-1', 'model-new');

    expect(repository.getLastProvider('device-1'), 'provider-new');
    expect(repository.getLastModel('device-1'), 'model-new');
    expect(
      preferences.getString('agent_route_device-1_provider'),
      'provider-new',
    );
    expect(
      preferences.getString('agent_route_device-1_model'),
      'model-new',
    );
  });

  test('unrelated preference keys are ignored', () async {
    SharedPreferences.setMockInitialValues({
      'unrelated_device-1_provider': 'provider-stale',
      'unrelated_device-1_model': 'model-stale',
    });
    final repository = DevicePreferencesRepositoryImpl(
      await SharedPreferences.getInstance(),
    );

    expect(repository.getLastProvider('device-1'), isNull);
    expect(repository.getLastModel('device-1'), isNull);
  });

  /// Regression coverage for the compile-time tray backend boundary.
  ///
  /// `tray_manager` transitively imports the `nativeapi`/`cnativeapi` FFI
  /// library, which cannot be compiled for the Web. These tests pin both halves
  /// of the boundary: the unsupported (non-io) adapter is a total no-op, and a
  /// native target resolves the native implementation instead of that no-op.
  group('tray manager backend boundary', () {
    test('unsupported adapter accepts initialize/menu/destroy without any effect', () async {
      const adapter = unsupported.UnsupportedTrayManagerAdapter();
      var clickEvents = 0;

      await adapter.initialize(
        iconAssetPath: 'assets/app-logo.png',
        tooltip: 'Sanad',
        onTrayIconClick: () => clickEvents++,
      );
      await adapter.setContextMenu([
        const TrayMenuItemDescriptor(key: 'show', label: 'Show'),
        const TrayMenuItemDescriptor.separator(),
      ]);
      await adapter.destroy();
      await adapter.destroy();

      expect(clickEvents, equals(0));
    });

    test('unsupported adapter satisfies the injectable tray adapter contract', () {
      expect(const unsupported.UnsupportedTrayManagerAdapter(), isA<TrayManagerAdapter>());
    });

    test('native targets resolve the native backend, not the unsupported no-op', () {
      final adapter = createPlatformTrayManagerAdapter();

      expect(adapter, isA<TrayManagerAdapter>());
      expect(adapter, isNot(isA<unsupported.UnsupportedTrayManagerAdapter>()));
    });
  });

  test(
    'writeText overwrites existing content and leaves no backup or temp files',
    () async {
      final tempRoot = await Directory.systemTemp.createTemp('sanad-secure-writer-');
      addTearDown(() async {
        if (await tempRoot.exists()) {
          await tempRoot.delete(recursive: true);
        }
      });
      final fakeHome = Directory(
        '${tempRoot.path}${Platform.pathSeparator}home',
      )..createSync(recursive: true);
      final writer = SecureSanadHomeWriter(fakeHome.path);

      await writer.writeText('settings.json', '{"v":1}');
      await writer.writeText('settings.json', '{"v":2}');

      final file = File(
        '${fakeHome.path}${Platform.pathSeparator}settings.json',
      );
      expect(await file.readAsString(), '{"v":2}');

      final leftovers = fakeHome
          .listSync()
          .where(
            (e) => e.path.endsWith('.bak') || e.path.contains('.tmp.'),
          )
          .toList();
      expect(leftovers, isEmpty);
    },
  );
}
