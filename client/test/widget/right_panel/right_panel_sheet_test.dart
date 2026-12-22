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
  }) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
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

  testWidgets('Escape closes one level only: the file tab, then the sheet', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    controller.open(RightPanelTab.file('a.dart'));

    await pumpSheetHost(tester, controller: controller);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsOneWidget);
    expect(controller.tabs.map((tab) => tab.id), [RightPanelTab.conversationDetailsId]);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
  });
}
