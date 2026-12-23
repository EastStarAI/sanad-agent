import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/core/navigation/conversation_destination.dart';
import 'package:sanad_client/core/navigation/navigation_history_controller.dart';
import 'package:sanad_client/features/home/presentation/widgets/status_bar.dart';
import 'package:sanad_client/features/home/presentation/widgets/workspace_shortcut_handler.dart';
import 'package:sanad_client/infrastructure/platform/tray_manager_backend.dart';
import 'package:sanad_client/infrastructure/platform/tray_manager_backend_unsupported.dart'
    as unsupported;
import 'package:sanad_client/infrastructure/platform/tray_menu_descriptor.dart';

void main() {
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

  // The workspace handler owns the desktop Ctrl+F / Cmd+F shortcut, so it must
  // dispatch a real search action even while a text field has focus.
  testWidgets('Ctrl+F and Cmd+F run search and move focus to its field', (
    tester,
  ) async {
    final editorFocus = FocusNode();
    final searchFocus = FocusNode();
    addTearDown(editorFocus.dispose);
    addTearDown(searchFocus.dispose);
    var searches = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorkspaceShortcutHandler(
            onSearch: () {
              searches++;
              searchFocus.requestFocus();
            },
            child: Column(
              children: [
                TextField(focusNode: editorFocus),
                TextField(
                  key: const Key('search_field'),
                  focusNode: searchFocus,
                ),
              ],
            ),
          ),
        ),
      ),
    );

    Future<void> press(LogicalKeyboardKey modifier) async {
      await tester.sendKeyDownEvent(modifier);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyF);
      await tester.sendKeyUpEvent(modifier);
      await tester.pump();
    }

    // Focus starts in the editor: the text field's own editing shortcuts must
    // not swallow the workspace search key.
    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    expect(editorFocus.hasFocus, isTrue);

    await press(LogicalKeyboardKey.controlLeft);
    expect(searches, 1);
    expect(searchFocus.hasFocus, isTrue);

    await tester.tap(find.byType(TextField).first);
    await tester.pump();
    await press(LogicalKeyboardKey.metaLeft);
    expect(searches, 2);
    expect(searchFocus.hasFocus, isTrue);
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
}
