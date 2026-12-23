import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/right_panel_registry.dart';

/// The phone presentation of the right panel.
///
/// Covers the two fixed stops (2/3 and full height), single compact header row
/// with registry-driven plus menu, Arabic RTL order, Back priority, drag/fling,
/// keyboard inset, 320 wide, large text scale, landscape, and touch targets.
void main() {
  Future<void> pumpSheetHost(
    WidgetTester tester, {
    required RightPanelController controller,
    RightPanelTabRegistry? registry,
    bool enabled = true,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 844),
    double textScale = 1.0,
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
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
      ),
    );
    await tester.pumpAndSettle();
  }

  RightPanelTabRegistry sizedBodiesRegistry() => RightPanelTabRegistry()
    ..register(
      RightPanelTabKind.file,
      builder: (context, tab) => switch (tab.id) {
        'empty' => const SizedBox.shrink(),
        'short' => const Text('short'),
        _ => ListView.builder(
            itemCount: 80,
            itemBuilder: (context, i) => SizedBox(height: 36, child: Text('row $i')),
          ),
      },
      label: (context, tab) => tab.id,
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

    // Arabic RTL order: plus button at physical right, strip middle, close at physical left.
    final addRect = tester.getRect(find.byKey(const Key('right_panel_add_tab_btn')));
    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    final closeRect = tester.getRect(find.byKey(const Key('right_panel_sheet_close_btn')));
    expect(addRect.left, greaterThanOrEqualTo(stripRect.right - 1));
    expect(closeRect.right, lessThanOrEqualTo(stripRect.left + 1));

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    expect(navigator.canPop(), isTrue, reason: 'the sheet is a route');

    await tester.tap(find.byKey(const Key('right_panel_sheet_close_btn')));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(navigator.canPop(), isFalse, reason: 'only the modal sheet route was added');
    expect(find.byKey(const Key('home_marker')), findsOneWidget);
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

  testWidgets('plus menu opens a closed Files tab and activates an open one without listing file tabs', (tester) async {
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

    // Choosing an already open kind activates it instead of duplicating.
    controller.activate(RightPanelTab.file('a.dart'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_add_files')));
    await tester.pumpAndSettle();
    expect(controller.tabs.where((t) => t.kind == RightPanelTabKind.files), hasLength(1));
    expect(controller.activeTab, const RightPanelTab.files());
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

  testWidgets('scrolls instead of overflowing when the keyboard leaves little height in landscape', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller, size: const Size(844, 390));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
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
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);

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
}
