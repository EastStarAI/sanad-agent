import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_cache_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_file_content.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_entry.dart';
import 'package:sanad_client/features/conversations/domain/models/workspace_tree_snapshot.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_cache_store.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/conversation_details_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/workspace_glass_surface.dart';

import '../../helpers/fake_conversation_repository.dart';
import '../../helpers/right_panel_registry.dart';

class _StubFileRepository extends FakeConversationRepository {
  Future<WorkspaceFileContent> Function(String path, int offset)? onRead;

  @override
  Future<WorkspaceFileContent> readWorkspaceFile(
    DeviceConfig agent,
    String sessionId, {
    required String workspaceId,
    required String path,
    int offset = 0,
    int? limit,
    String? expectedRevision,
  }) async =>
      onRead!(path, offset);
}

/// The phone presentation of the right panel.
///
/// Covers the two fixed stops (2/3 and full height), single compact header row
/// with registry-driven plus menu, Arabic RTL order, Back priority, drag/fling,
/// keyboard inset, 320 wide, large text scale, and touch targets.
void main() {
  Future<void> pumpSheetHost(
    WidgetTester tester, {
    required RightPanelController controller,
    RightPanelTabRegistry? registry,
    bool enabled = true,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 844),
    double textScale = 1.0,
    TargetPlatform platform = TargetPlatform.android,
    bool? backgroundCapable,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    final app = MaterialApp(
      theme: ThemeData(platform: platform),
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: RightPanelSheetHost(
        controller: controller,
        registry: registry ?? buildTestRightPanelRegistry(),
        enabled: enabled,
        child: const Scaffold(
          body: Center(child: Text('home marker', key: Key('home_marker'))),
        ),
      ),
    );
    await tester.pumpWidget(
      withRightPanelMenuScopes(
        app,
        deviceId: 'device-1',
        backgroundCapable: backgroundCapable ?? false,
      ),
    );
    await tester.pumpAndSettle();
  }

  RightPanelTabRegistry sizedBodiesRegistry() => RightPanelTabRegistry()
    ..register(
      RightPanelTabKind.files,
      builder: (context, tab) => switch (tab.filePath) {
        'empty' => const SizedBox.shrink(),
        'short' => const Text('short'),
        _ => ListView.builder(
            itemCount: 80,
            itemBuilder: (context, i) => SizedBox(height: 36, child: Text('row $i')),
          ),
      },
      label: (context, tab) => tab.filePath ?? 'Files',
    );

  Future<void> sendSystemBack(WidgetTester tester) async {
    final message = const JSONMethodCodec().encodeMethodCall(
      const MethodCall('popRoute'),
    );
    await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'flutter/navigation',
      message,
      (_) {},
    );
    await tester.pumpAndSettle();
  }

  testWidgets('opens one modal sheet over the conversation in Arabic RTL with compact header order', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpSheetHost(tester, controller: controller, locale: const Locale('ar'));

    final sheet = find.byKey(const Key('right_panel_sheet'));
    expect(sheet, findsOneWidget);
    expect(find.byKey(const Key('home_marker')), findsOneWidget, reason: 'no separate conversation screen');
    expect(Directionality.of(tester.element(sheet)), TextDirection.rtl);
    expect(find.text('اللوحة'), findsNothing);
    expect(find.byKey(const Key('right_panel_chevron_btn')), findsNothing);
    expect(find.byKey(const Key('right_panel_resize_handle')), findsNothing, reason: 'the sheet has no handle');

    // Arabic RTL order: tabs at physical right, plus right after the last
    // tab, close at physical left.
    final addRect = tester.getRect(find.byKey(const Key('right_panel_add_tab_btn')));
    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    final closeRect = tester.getRect(find.byKey(const Key('right_panel_sheet_close_btn')));
    expect(addRect.right, closeTo(stripRect.left, 1));
    expect(closeRect.left, closeTo(tester.getRect(sheet).left, 1));
    expect(closeRect.right, lessThan(addRect.left));

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    expect(navigator.canPop(), isTrue, reason: 'the sheet is a route');

    await tester.tap(find.byKey(const Key('right_panel_sheet_close_btn')));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(navigator.canPop(), isFalse, reason: 'only the modal sheet route was added');
    expect(find.byKey(const Key('home_marker')), findsOneWidget);
  });

  testWidgets('the sheet paints the shared workspace glass instead of an opaque surface', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpSheetHost(tester, controller: controller);

    final sheet = find.byKey(const Key('right_panel_sheet'));
    expect(sheet, findsOneWidget);
    expect(tester.widget(sheet), isA<WorkspaceGlassSurface>());
    expect(
      tester.widget<WorkspaceGlassSurface>(sheet).borderRadius,
      const BorderRadius.vertical(top: Radius.circular(16)),
      reason: 'the sheet keeps its rounded top over the shared glass',
    );
    final material = tester.widget<Material>(find.descendant(of: sheet, matching: find.byType(Material)).first);
    expect(
      material.type,
      MaterialType.transparency,
      reason: 'the sheet adds no opaque fill over the glass',
    );
  });

  testWidgets('Android Back closes a file tab while another remains, then only the sheet', (
    tester,
  ) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));
    controller.open(RightPanelTab.file('b.dart'));

    await pumpSheetHost(tester, controller: controller);
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);

    await sendSystemBack(tester);
    expect(controller.tabs.map((tab) => tab.id), [RightPanelTab.conversationDetailsId, 'a.dart']);
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);

    await sendSystemBack(tester);
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(find.byKey(const Key('home_marker')), findsOneWidget, reason: 'the conversation is never popped');
    expect(controller.isOpen, isFalse);
    expect(controller.tabs, hasLength(2), reason: 'a dismissal preserves tabs');
  });

  testWidgets('iOS swipe-down dismisses the sheet and preserves tabs', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);
    await tester.drag(find.byKey(const Key('right_panel_drag_handle')), const Offset(0, 700));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(controller.isOpen, isFalse);
    expect(controller.tabs, hasLength(2));

    // A dismissed sheet is never reopened by itself.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
  });

  testWidgets('opens at 2/3 and full height identically for empty, short, and long bodies', (tester) async {
    final lowerHeights = <double>[];
    final upperHeights = <double>[];
    for (final id in ['empty', 'short', 'long']) {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      controller.open(RightPanelTab.file(id));
      await pumpSheetHost(tester, controller: controller, registry: sizedBodiesRegistry());
      lowerHeights.add(tester.getRect(find.byKey(const Key('right_panel_sheet'))).height);

      await tester.drag(find.byKey(const Key('right_panel_drag_handle')), const Offset(0, -320));
      await tester.pumpAndSettle();
      upperHeights.add(tester.getRect(find.byKey(const Key('right_panel_sheet'))).height);

      if (id == 'long') {
        // Dragging down inside a scrollable body at offset 0 shrinks the sheet to 2/3.
        await tester.drag(find.text('row 0'), const Offset(0, 260));
        await tester.pumpAndSettle();
        expect(tester.getRect(find.byKey(const Key('right_panel_sheet'))).height, closeTo(844 * 2 / 3, 2));
      }

      controller.dismiss();
      await tester.pumpAndSettle();
    }

    expect(lowerHeights[0], closeTo(844 * 2 / 3, 2));
    expect(lowerHeights[1], closeTo(lowerHeights[0], 1));
    expect(lowerHeights[2], closeTo(lowerHeights[0], 1));
    expect(upperHeights[0], closeTo(844, 2));
    expect(upperHeights[1], closeTo(upperHeights[0], 1));
    expect(upperHeights[2], closeTo(upperHeights[0], 1));
  });

  testWidgets('drag up, drag down once to 2/3, drag down again to dismiss; tab switch keeps stop', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);
    final sheet = find.byKey(const Key('right_panel_sheet'));
    final handle = find.byKey(const Key('right_panel_drag_handle'));
    expect(tester.getRect(sheet).height, closeTo(844 * 2 / 3, 2));

    // Drag up via the tab row reaches full height.
    await tester.drag(find.byKey(const Key('right_panel_tab_strip')), const Offset(0, -320));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet).height, closeTo(844, 2));

    // Switching, opening, and closing tabs keep full height.
    controller.activate(const RightPanelTab.conversationDetails());
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet).height, closeTo(844, 2));
    controller.open(RightPanelTab.file('b.dart'));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet).height, closeTo(844, 2));
    controller.close(RightPanelTab.file('b.dart'));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet).height, closeTo(844, 2));

    // First drag down from full height stops at 2/3.
    await tester.drag(handle, const Offset(0, 260));
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(tester.getRect(sheet).height, closeTo(844 * 2 / 3, 2));

    // Switching tabs keeps 2/3.
    controller.activate(RightPanelTab.file('a.dart'));
    await tester.pumpAndSettle();
    expect(tester.getRect(sheet).height, closeTo(844 * 2 / 3, 2));

    // Second drag down from 2/3 dismisses and preserves tabs.
    await tester.drag(handle, const Offset(0, 420));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(controller.isOpen, isFalse);
    expect(controller.tabs, hasLength(2));
  });

  testWidgets('fling up expands from 2/3 to full height', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpSheetHost(tester, controller: controller);
    await tester.fling(find.byKey(const Key('right_panel_drag_handle')), const Offset(0, -180), 1200);
    await tester.pumpAndSettle();

    expect(tester.getRect(find.byKey(const Key('right_panel_sheet'))).height, closeTo(844, 2));
  });

  testWidgets('plus menu adds the Files tab without listing file tabs, then activates it instead of duplicating', (
    tester,
  ) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);

    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_add_files')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_add_conversationDetails')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_add_file')), findsNothing);

    await tester.tap(find.byKey(const Key('right_panel_add_files')));
    await tester.pumpAndSettle();
    expect(controller.tabs, contains(const RightPanelTab.files()));
    expect(controller.activeTab, const RightPanelTab.files());

    // Choosing the same tree-only Files tab again activates it instead of duplicating.
    controller.activate(RightPanelTab.file('a.dart'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_add_files')));
    await tester.pumpAndSettle();
    expect(controller.tabs.where((t) => t.kind == RightPanelTabKind.files), hasLength(2));
    expect(controller.tabs.where((t) => t.kind == RightPanelTabKind.files && t.filePath == null), hasLength(1));
    expect(controller.activeTab, const RightPanelTab.files());
  });

  testWidgets('sheet plus menu hides Background tasks without the Agent capability', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    await pumpSheetHost(tester, controller: controller, backgroundCapable: false);

    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_add_backgroundTasks')), findsNothing);
    expect(find.byKey(const Key('right_panel_add_conversationDetails')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_add_files')), findsOneWidget);
  });

  testWidgets('sheet plus menu offers Background tasks third with the Agent capability', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    await pumpSheetHost(tester, controller: controller, backgroundCapable: true);

    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    final details = find.byKey(const Key('right_panel_add_conversationDetails'));
    final files = find.byKey(const Key('right_panel_add_files'));
    final background = find.byKey(const Key('right_panel_add_backgroundTasks'));
    expect(details, findsOneWidget);
    expect(files, findsOneWidget);
    expect(background, findsOneWidget);
    expect(tester.getTopLeft(details).dy, lessThan(tester.getTopLeft(files).dy));
    expect(tester.getTopLeft(files).dy, lessThan(tester.getTopLeft(background).dy));
  });

  testWidgets('respects a 300 px keyboard inset', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpSheetHost(tester, controller: controller);
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    final sheetRect = tester.getRect(find.byKey(const Key('right_panel_sheet')));
    expect(sheetRect.bottom, 844 - 300);
  });

  testWidgets('scrolls instead of overflowing when the keyboard leaves little height', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);
    tester.view.viewInsets = const FakeViewPadding(bottom: 760);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final closeSize = tester.getSize(find.byKey(const Key('right_panel_sheet_close_btn')));
    expect(closeSize.width, greaterThanOrEqualTo(48));
    expect(closeSize.height, greaterThanOrEqualTo(48));

    final sheetRect = tester.getRect(find.byKey(const Key('right_panel_sheet')));
    await tester.drag(find.byKey(const Key('right_panel_sheet')), const Offset(0, -200));
    await tester.pumpAndSettle();
    final scrolledBodyRect = tester.getRect(find.text('file body a.dart'));
    expect(scrolledBodyRect.top, lessThan(sheetRect.bottom));
    expect(scrolledBodyRect.bottom, greaterThan(sheetRect.top));
  });

  testWidgets('renders cleanly at 320 wide and with large text scale', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(const RightPanelTab.files());
    controller.open(RightPanelTab.file('very_long_file_name.dart'));

    await pumpSheetHost(tester, controller: controller, size: const Size(320, 640), textScale: 1.8);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('right_panel_add_tab_btn')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_sheet_close_btn')), findsOneWidget);
  });

  testWidgets('keeps 48 px touch targets and 34 px visual tab chip', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);

    final sheetRect = tester.getRect(find.byKey(const Key('right_panel_sheet')));
    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    final addRect = tester.getRect(find.byKey(const Key('right_panel_add_tab_btn')));
    final closeRect = tester.getRect(find.byKey(const Key('right_panel_sheet_close_btn')));
    expect(addRect.left, closeTo(stripRect.right, 1));
    expect(closeRect.right, closeTo(sheetRect.right, 1));
    expect(closeRect.left, greaterThan(addRect.right));

    for (final key in <Key>[
      const Key('right_panel_add_tab_btn'),
      const Key('right_panel_sheet_close_btn'),
      const Key('right_panel_tab_a.dart'),
      const Key('right_panel_tab_close_a.dart'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.width, greaterThanOrEqualTo(48), reason: '$key');
      expect(size.height, greaterThanOrEqualTo(48), reason: '$key');
    }

    final chipContainer = find.descendant(
      of: find.byKey(const Key('right_panel_tab_strip')),
      matching: find.byWidgetPredicate((w) => w is Container && w.constraints?.maxHeight == RightPanelSheet.chipHeight),
    );
    expect(chipContainer, findsWidgets);
  });

  testWidgets('keeps the active strip item visible and scrolls horizontally', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    for (var index = 0; index < 12; index++) {
      controller.open(RightPanelTab.file('file_$index.dart'));
    }

    await pumpSheetHost(tester, controller: controller);
    await tester.pumpAndSettle();

    final strip = find.byKey(const Key('right_panel_tab_strip'));
    final stripRect = tester.getRect(strip);
    final activeRect = tester.getRect(find.byKey(const Key('right_panel_tab_file_11.dart')));
    expect(activeRect.left, greaterThanOrEqualTo(stripRect.left - 1));
    expect(activeRect.right, lessThanOrEqualTo(stripRect.right + 1));

    await tester.drag(strip, const Offset(400, 0));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(find.descendant(of: strip, matching: find.byType(Scrollable))).position.pixels,
        lessThan(tester.state<ScrollableState>(find.descendant(of: strip, matching: find.byType(Scrollable))).position.maxScrollExtent));
  });

  testWidgets('Escape dismisses the sheet even when another file tab remains', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));
    controller.open(RightPanelTab.file('b.dart'));

    await pumpSheetHost(tester, controller: controller);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(controller.isOpen, isFalse);
    expect(
      controller.tabs.map((tab) => tab.id),
      [RightPanelTab.conversationDetailsId, 'a.dart', 'b.dart'],
      reason: 'Escape dismisses the sheet, it never closes a tab',
    );
  });

  testWidgets('short tab center selects the tab instead of closing it', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('a'));
    controller.open(RightPanelTab.file('b'));

    await pumpSheetHost(tester, controller: controller);

    await tester.tap(find.byKey(const Key('right_panel_tab_a')));
    await tester.pumpAndSettle();

    expect(controller.tabs.map((tab) => tab.id), ['a', 'b'], reason: 'tapping tab center must never close it');
    expect(controller.activeTab?.id, 'a');

    await tester.tap(find.byKey(const Key('right_panel_tab_close_a')));
    await tester.pumpAndSettle();
    expect(controller.tabs.map((tab) => tab.id), ['b']);
  });

  testWidgets('last file tab Back dismisses sheet and no Back chevron tooltip exists', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(const RightPanelTab.files());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);
    expect(find.byKey(const Key('right_panel_chevron_btn')), findsNothing);
    expect(find.byTooltip('Back'), findsNothing);

    await sendSystemBack(tester);
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(controller.isOpen, isFalse);
    expect(controller.tabs, hasLength(3), reason: 'Back on last file tab dismisses sheet and keeps tabs');
  });

  Future<({RightPanelController panel, RightPanelTabRegistry registry, FileViewerStore fileStore, FilesTreeController filesController})>
      buildRealTabs() async {
    final device = DeviceConfig(id: 'd1', name: 'MacBook', isOnline: true);
    final transport = _StubFileRepository();
    transport.browseWorkspaceTreeHandler = ({agent, workspaceId, path}) async => WorkspaceTreeSnapshot(
          workspaceId: 'ws-1',
          rootPath: '/repo',
          path: '/repo',
          parentPath: null,
          entries: [
            for (var i = 0; i < 40; i++)
              WorkspaceTreeEntry(
                name: 'file_$i.dart',
                path: '/repo/file_$i.dart',
                relativePath: 'file_$i.dart',
                isDirectory: false,
                size: 100 + i,
              ),
          ],
          truncated: false,
        );
    transport.onRead = (path, offset) async {
      if (path == 'long.txt') {
        if (offset == 0) {
          // Over the selectable-text cap, so the viewer keeps the lazy plain rows.
          final content = List.generate(2000, (i) => 'line ${i + 1} of the long file').join('\n');
          return WorkspaceFileContent(
            state: WorkspaceFileReadState.content,
            path: path,
            content: content,
            size: content.length + 100,
            truncated: true,
            nextOffset: 200,
            revision: 'r1',
          );
        }
        final content = List.generate(50, (i) => 'line ${i + 2001} of the long file').join('\n');
        return WorkspaceFileContent(
          state: WorkspaceFileReadState.content,
          path: path,
          content: content,
          size: content.length + 2000,
          revision: 'r1',
        );
      }
      if (path == 'code.dart') {
        final content = List.generate(120, (i) => 'final value$i = $i; // ${'x' * 80}').join('\n');
        return WorkspaceFileContent(
          state: WorkspaceFileReadState.content,
          path: path,
          content: content,
          size: content.length,
          revision: 'r1',
        );
      }
      final content = List.generate(80, (i) => '## Heading $i\n\nParagraph text $i').join('\n\n');
      return WorkspaceFileContent(
        state: WorkspaceFileReadState.content,
        path: path,
        content: content,
        size: content.length,
        revision: 'r1',
      );
    };

    final repository = ConversationCacheRepository(cache: ConversationCacheStore(), transport: transport);
    final fileSource = WorkspaceFileContentSource(repository);
    final filesController = FilesTreeController(source: fileSource);
    final fileStore = FileViewerStore(source: fileSource);
    final panel = RightPanelController();
    addTearDown(filesController.dispose);
    addTearDown(fileStore.dispose);
    addTearDown(panel.dispose);

    final session = Session(
      id: 's1',
      title: 'Long conversation title for testing details tab inside the sheet',
      modelDisplay: 'Sanad Savant',
      modelProvider: 'anthropic',
      workspacePath: '/agent/workspaces/demo',
      createdAt: DateTime(2026, 1, 1),
      updatedAt: DateTime(2026, 1, 2),
    );

    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.files,
        builder: (context, tab) => FilesTab(
          treeController: filesController,
          fileStore: fileStore,
          panel: panel,
          device: device,
          sessionId: 's1',
          workspaceId: 'ws-1',
          tab: tab,
        ),
        label: (context, tab) => tab.filePath ?? 'Files',
      )
      ..register(
        RightPanelTabKind.conversationDetails,
        builder: (context, tab) => ConversationDetailsTab(
          session: session,
          device: device,
        ),
        label: (context, tab) => 'Details',
      )
      ..register(
        RightPanelTabKind.backgroundTasks,
        builder: (context, tab) => BackgroundTasksTab(
          view: BackgroundTasksView.fromState([
            // Enough short tool rows to overflow the sheet viewport so the
            // drag-chaining and per-tab offset tests have scroll extent.
            for (var i = 0; i < 40; i++)
              CanonicalEvent(
                id: 'tool-task-$i',
                kind: EventKind.toolCall,
                status: EventStatus.done,
                timestamp: DateTime.utc(2026, 1, 1, 12, i),
                toolCallId: 'call-$i',
                tool: {
                  'name': 'shell_execute',
                  'input': {'command': 'sleep 10'},
                  'output': 'partial output',
                },
                metadata: {
                  'background': {
                    'state': 'running',
                    'task_id': 'task-$i',
                    'moved_at': DateTime.utc(2026, 1, 1, 12, i).toIso8601String(),
                  },
                },
              ),
          ]),
          onCancelTask: (_) async => true,
        ),
        label: (context, tab) => 'Background tasks',
      );
    return (panel: panel, registry: registry, fileStore: fileStore, filesController: filesController);
  }

  // Body-drag chaining across every real tab body on both iOS (bouncing) and
  // Android (clamping) scroll physics.
  for (final platform in <TargetPlatform>[TargetPlatform.iOS, TargetPlatform.android]) {
    final platformName = platform == TargetPlatform.iOS ? 'iOS' : 'Android';

    for (final spec in <(String name, RightPanelTab tab, Finder Function() dragTarget, Finder Function() scrollableFinder, bool checkScrolledList, bool checkLoadMore)>[
      (
        'file tree',
        const RightPanelTab.files(),
        () => find.descendant(of: find.byKey(const Key('right_panel_files_tree_pane')), matching: find.byType(ListView)),
        () => find.descendant(
          of: find.descendant(of: find.byKey(const Key('right_panel_files_tree_pane')), matching: find.byType(ListView)),
          matching: find.byType(Scrollable),
        ),
        true,
        false,
      ),
      (
        'plain list',
        RightPanelTab.file('long.txt'),
        () => find.byKey(const Key('right_panel_file_plain_list')),
        () => find.descendant(of: find.byKey(const Key('right_panel_file_plain_list')), matching: find.byType(Scrollable)),
        true,
        true,
      ),
      (
        'code',
        RightPanelTab.file('code.dart'),
        () => find.byKey(const Key('right_panel_file_code')),
        () => find
            .descendant(
              of: find.byKey(const Key('right_panel_file_code')),
              matching: find.byWidgetPredicate((w) => w is Scrollable && w.axis == Axis.vertical),
            )
            .first,
        true,
        false,
      ),
      (
        'markdown',
        RightPanelTab.file('doc.md'),
        () => find.byKey(const Key('right_panel_file_markdown')),
        () => find.descendant(of: find.byKey(const Key('right_panel_file_markdown')), matching: find.byType(Scrollable)),
        true,
        false,
      ),
      (
        'Details',
        const RightPanelTab.conversationDetails(),
        () => find.byType(ConversationDetailsTab),
        () => find.descendant(of: find.byType(ConversationDetailsTab), matching: find.byType(Scrollable)),
        false,
        false,
      ),
      (
        'Background tasks',
        const RightPanelTab.backgroundTasks(),
        () => find.descendant(of: find.byType(BackgroundTasksTab), matching: find.byType(ListView)),
        () => find.descendant(of: find.byType(BackgroundTasksTab), matching: find.byType(Scrollable)).first,
        true,
        false,
      ),
    ]) {
      testWidgets('$platformName body drag chains sheet and list for ${spec.$1}', (tester) async {
        final ctx = await buildRealTabs();
        ctx.panel.open(spec.$2);
        await pumpSheetHost(tester, controller: ctx.panel, registry: ctx.registry, platform: platform);

        final sheet = find.byKey(const Key('right_panel_sheet'));
        expect(tester.getRect(sheet).height, closeTo(844 * 2 / 3, 2));

        final physicsText = tester.state<ScrollableState>(spec.$4()).position.physics.toString();
        expect(
          physicsText,
          contains(platform == TargetPlatform.iOS ? 'Bouncing' : 'Clamping'),
          reason: 'must test real $platformName physics',
        );

        // Flinging the body at its top chains in both directions as well.
        await tester.fling(spec.$3(), const Offset(0, -220), 1400);
        await tester.pumpAndSettle();
        expect(tester.getRect(sheet).height, closeTo(844, 2), reason: '${spec.$1} fling up at 2/3 -> full');
        await tester.fling(spec.$3(), const Offset(0, 220), 1400);
        await tester.pumpAndSettle();
        expect(sheet, findsOneWidget);
        expect(tester.getRect(sheet).height, closeTo(844 * 2 / 3, 2), reason: '${spec.$1} fling down at full -> 2/3');

        // At 2/3, drag up on the body list at its top expands sheet to full.
        await tester.drag(spec.$3(), const Offset(0, -320));
        await tester.pumpAndSettle();
        expect(tester.getRect(sheet).height, closeTo(844, 2), reason: '${spec.$1} drag up at 2/3 -> full');
        if (spec.$1 == 'code') {
          expect(find.byKey(const Key('right_panel_file_code_horizontal')), findsOneWidget);
        }

        if (spec.$5) {
          // Scroll down into the list at full height, then drag down: only scrolls list.
          final pos = tester.state<ScrollableState>(spec.$4()).position;
          pos.jumpTo(200);
          await tester.pumpAndSettle();
          final beforeDown = pos.pixels;
          expect(beforeDown, greaterThan(0));
          await tester.drag(spec.$3(), const Offset(0, 120));
          await tester.pumpAndSettle();
          expect(tester.getRect(sheet).height, closeTo(844, 2), reason: '${spec.$1} scrolled list drag stays full');
          expect(pos.pixels, lessThan(beforeDown), reason: '${spec.$1} scrolled list drag scrolls back');
          pos.jumpTo(0);
          await tester.pumpAndSettle();
        }

        if (spec.$6) {
          await tester.tap(find.byKey(const Key('right_panel_file_load_more_btn')));
          await tester.pumpAndSettle();
          expect(ctx.fileStore.entryFor('long.txt').lines, hasLength(2050));
          expect(find.byKey(const Key('right_panel_file_load_more_btn')), findsNothing);
        }

        // At full height and list at top, drag down shrinks to 2/3.
        await tester.drag(spec.$3(), const Offset(0, 260));
        await tester.pumpAndSettle();
        expect(sheet, findsOneWidget);
        expect(tester.getRect(sheet).height, closeTo(844 * 2 / 3, 2), reason: '${spec.$1} drag down at full -> 2/3');

        // At 2/3 and list at top, drag down again closes sheet keeping tabs.
        // Small steps lay the body out at every height on the way down.
        final closing = await tester.startGesture(tester.getCenter(spec.$3()));
        for (var i = 0; i < 28; i++) {
          await closing.moveBy(const Offset(0, 20));
          await tester.pump(const Duration(milliseconds: 16));
        }
        await closing.up();
        await tester.pumpAndSettle();
        expect(sheet, findsNothing, reason: '${spec.$1} drag down at 2/3 -> closed');
        expect(ctx.panel.isOpen, isFalse);
        expect(ctx.panel.tabs, [spec.$2]);
      });
    }
  }

  testWidgets('a real file stays readable when the keyboard leaves little height', (tester) async {
    final ctx = await buildRealTabs();
    ctx.panel.open(RightPanelTab.file('long.txt'));
    tester.view.viewInsets = const FakeViewPadding(bottom: 700);
    await pumpSheetHost(tester, controller: ctx.panel, registry: ctx.registry);
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('right_panel_file_plain_list')), findsOneWidget);
  });

  // Verifies switching tabs in the sheet preserves each tab's own scroll offset
  // without sharing one ScrollPosition across two lists.
  testWidgets('sheet tab switch keeps each tab scroll offset independently', (tester) async {
    final ctx = await buildRealTabs();
    ctx.panel.open(const RightPanelTab.files());
    await pumpSheetHost(tester, controller: ctx.panel, registry: ctx.registry, platform: TargetPlatform.iOS);

    final filesList = find.descendant(
      of: find.byKey(const Key('right_panel_files_tree_pane')),
      matching: find.byType(ListView),
    );
    final filesScroll = find.descendant(of: filesList, matching: find.byType(Scrollable));
    await tester.drag(filesList, const Offset(0, -320));
    await tester.pumpAndSettle();
    await tester.drag(filesList, const Offset(0, -240));
    await tester.pumpAndSettle();
    final savedFilesOffset = ctx.filesController.scrollOffset;
    expect(savedFilesOffset, greaterThan(0));

    ctx.panel.open(RightPanelTab.file('long.txt'));
    await tester.pumpAndSettle();
    final plainScroll = find.descendant(of: find.byKey(const Key('right_panel_file_plain_list')), matching: find.byType(Scrollable));
    expect(tester.state<ScrollableState>(plainScroll).position.pixels, 0);

    await tester.drag(plainScroll, const Offset(0, -240));
    await tester.pumpAndSettle();
    final savedPlainOffset = ctx.fileStore.entryFor('long.txt').scrollOffset;
    expect(savedPlainOffset, greaterThan(0));

    ctx.panel.activate(const RightPanelTab.files());
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(filesScroll).position.pixels, closeTo(savedFilesOffset, 1));

    ctx.panel.activate(RightPanelTab.file('long.txt'));
    await tester.pumpAndSettle();
    expect(tester.state<ScrollableState>(plainScroll).position.pixels, closeTo(savedPlainOffset, 1));

    // The Background tasks list keeps its own place through the same switch.
    ctx.panel.open(const RightPanelTab.backgroundTasks());
    await tester.pumpAndSettle();
    final backgroundScroll = find
        .descendant(of: find.byType(BackgroundTasksTab), matching: find.byType(Scrollable))
        .first;
    await tester.drag(backgroundScroll, const Offset(0, -240));
    await tester.pumpAndSettle();
    final savedBackgroundOffset = tester.state<ScrollableState>(backgroundScroll).position.pixels;
    expect(savedBackgroundOffset, greaterThan(0));

    ctx.panel.activate(const RightPanelTab.files());
    await tester.pumpAndSettle();
    ctx.panel.activate(const RightPanelTab.backgroundTasks());
    await tester.pumpAndSettle();
    expect(
      tester.state<ScrollableState>(backgroundScroll).position.pixels,
      closeTo(savedBackgroundOffset, 1),
    );
  });
}
