import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

import '../../helpers/right_panel_registry.dart';

/// The phone presentation of the right panel.
///
/// Covers the 390x844 Arabic RTL surface, the modal-sheet-only navigation
/// model, Android Back priority, iOS swipe-down, the in-sheet chevron, the
/// keyboard inset, touch targets, strip visibility, and Escape.
void main() {
  Future<void> pumpSheetHost(
    WidgetTester tester, {
    required RightPanelController controller,
    bool enabled = true,
    Locale locale = const Locale('en'),
    Size size = const Size(390, 844),
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RightPanelSheetHost(
          controller: controller,
          registry: buildTestRightPanelRegistry(),
          enabled: enabled,
          child: const Scaffold(
            body: Center(child: Text('home marker', key: Key('home_marker'))),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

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

  testWidgets('opens one modal sheet over the conversation in Arabic RTL', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpSheetHost(tester, controller: controller, locale: const Locale('ar'));

    final sheet = find.byKey(const Key('right_panel_sheet'));
    expect(sheet, findsOneWidget);
    expect(find.byKey(const Key('home_marker')), findsOneWidget, reason: 'no separate conversation screen');
    expect(Directionality.of(tester.element(sheet)), TextDirection.rtl);
    expect(find.text('اللوحة'), findsOneWidget);
    expect(find.byKey(const Key('right_panel_resize_handle')), findsNothing, reason: 'the sheet has no handle');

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
    await tester.drag(find.text('file body a.dart'), const Offset(0, 700));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(controller.isOpen, isFalse);
    expect(controller.tabs, hasLength(2));

    // A dismissed sheet is never reopened by itself.
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
  });

  testWidgets('the in-sheet chevron closes only the active file tab', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));
    controller.open(RightPanelTab.file('b.dart'));

    await pumpSheetHost(tester, controller: controller);
    await tester.tap(find.byKey(const Key('right_panel_chevron_btn')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    expect(controller.isOpen, isTrue);
    expect(controller.tabs.map((tab) => tab.id), [RightPanelTab.conversationDetailsId, 'a.dart']);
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

    // Landscape phone: 390 high with a 300 px keyboard inset leaves 90 px,
    // less than the fixed handle, header and strip together.
    await pumpSheetHost(tester, controller: controller, size: const Size(844, 390));
    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final closeSize = tester.getSize(find.byKey(const Key('right_panel_sheet_close_btn')));
    expect(closeSize.width, greaterThanOrEqualTo(48));
    expect(closeSize.height, greaterThanOrEqualTo(48));

    // The content stays reachable by scrolling, so the body is never lost.
    final sheetRect = tester.getRect(find.byKey(const Key('right_panel_sheet')));
    await tester.drag(find.byKey(const Key('right_panel_sheet')), const Offset(0, -200));
    await tester.pumpAndSettle();
    final scrolledBodyRect = tester.getRect(find.text('file body a.dart'));
    expect(scrolledBodyRect.top, lessThan(sheetRect.bottom));
    expect(scrolledBodyRect.bottom, greaterThan(sheetRect.top));
  });

  testWidgets('keeps 48 px touch targets', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);

    for (final key in <Key>[
      const Key('right_panel_sheet_close_btn'),
      const Key('right_panel_chevron_btn'),
      const Key('right_panel_tab_close_a.dart'),
    ]) {
      final size = tester.getSize(find.byKey(key));
      expect(size.width, greaterThanOrEqualTo(48), reason: '$key');
      expect(size.height, greaterThanOrEqualTo(48), reason: '$key');
    }
  });

  testWidgets('keeps the active strip item visible', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    for (var index = 0; index < 12; index++) {
      controller.open(RightPanelTab.file('file_$index.dart'));
    }

    await pumpSheetHost(tester, controller: controller);
    await tester.pumpAndSettle();

    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    final activeRect = tester.getRect(find.byKey(const Key('right_panel_tab_file_11.dart')));
    expect(activeRect.left, greaterThanOrEqualTo(stripRect.left - 1));
    expect(activeRect.right, lessThanOrEqualTo(stripRect.right + 1));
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

  testWidgets('opens at 2/3 and snaps to full height regardless of body length', (tester) async {
    final heights = <double>[];
    for (final tab in [
      RightPanelTab.file('empty'),
      RightPanelTab.file('short'),
      RightPanelTab.file('long'),
    ]) {
      final controller = RightPanelController();
      addTearDown(controller.dispose);
      controller.open(tab);
      await pumpSheetHost(tester, controller: controller);
      heights.add(tester.getRect(find.byKey(const Key('right_panel_sheet'))).height);
    }

    expect(heights[0], closeTo(844 * 2 / 3, 2));
    expect(heights[1], closeTo(heights[0], 1));
    expect(heights[2], closeTo(heights[0], 1));
  });
}
