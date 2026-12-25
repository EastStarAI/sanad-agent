import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/sidebar/sidebar_composition.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_host.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_toggle_button.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/right_panel_registry.dart';

Future<void> pumpHost(
  WidgetTester tester, {
  required RightPanelController controller,
  required RightPanelTabRegistry registry,
  double width = 380,
  Locale locale = const Locale('en'),
  bool? backgroundCapable,
}) {
  final app = MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Align(
        alignment: AlignmentDirectional.centerStart,
        child: RightPanelHost(width: width, controller: controller, registry: registry),
      ),
    ),
  );
  return tester.pumpWidget(
    withRightPanelMenuScopes(
      app,
      deviceId: 'device-1',
      backgroundCapable: backgroundCapable ?? false,
    ),
  );
}

void main() {
  testWidgets('renders the active tab body and leaves closing to the window toggle', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());

    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.text('details body'), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_conversationDetails')), findsOneWidget);
    expect(
      find.byKey(const Key('right_panel_close_btn')),
      findsNothing,
      reason: 'the fixed window toggle is the one close control of the dock',
    );
  });

  testWidgets('activating a tab swaps the body and closing it removes the tab', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('lib/a.dart'));
    controller.open(RightPanelTab.file('lib/b.dart'));

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());
    expect(find.text('file body lib/b.dart'), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_tab_lib/a.dart')));
    await tester.pump();
    expect(find.text('file body lib/a.dart'), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_tab_close_lib/a.dart')));
    await tester.pump();
    expect(controller.tabs.map((tab) => tab.id), ['lib/b.dart']);
    expect(find.text('file body lib/b.dart'), findsOneWidget);
  });

  testWidgets('dock header rests on the sidebar top row and selects a short tab center', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('a'));
    controller.open(RightPanelTab.file('b'));

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());

    expect(find.text('Panel'), findsNothing);
    expect(find.byKey(const Key('right_panel_add_tab_btn')), findsOneWidget);
    expect(
      tester.getSize(find.byKey(const Key('right_panel_tab_strip'))).height,
      RightPanelHost.headerHeight(AppPlatform.isMacOS),
      reason: 'the row derives its height from the sidebar top row, not a second set of numbers',
    );
    expect(
      tester.getRect(find.byKey(const Key('right_panel_add_tab_btn'))).left -
          tester.getRect(find.byKey(const Key('right_panel_tab_close_b'))).right,
      lessThanOrEqualTo(4),
      reason: 'LTR: the plus menu stands directly beside the last tab',
    );

    // Center of a short tab selects it instead of hitting its close button.
    await tester.tap(find.byKey(const Key('right_panel_tab_a')));
    await tester.pump();
    expect(controller.tabs, hasLength(2));
    expect(controller.activeTab?.id, 'a');
  });

  testWidgets('dock plus menu opens closed Files tab and activates open one without file tabs', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());

    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_add_files')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_add_file')), findsNothing);

    await tester.tap(find.byKey(const Key('right_panel_add_files')));
    await tester.pumpAndSettle();
    expect(controller.tabs, [const RightPanelTab.conversationDetails(), const RightPanelTab.files()]);
    expect(controller.activeTab, const RightPanelTab.files());

    controller.activate(const RightPanelTab.conversationDetails());
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('right_panel_add_files')));
    await tester.pumpAndSettle();
    expect(controller.tabs.where((t) => t.kind == RightPanelTabKind.files), hasLength(1));
    expect(controller.activeTab, const RightPanelTab.files());
  });

  testWidgets('dock plus menu follows the last tab in RTL', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpHost(
      tester,
      controller: controller,
      registry: buildTestRightPanelRegistry(),
      locale: const Locale('ar'),
    );

    expect(find.text('اللوحة'), findsNothing);
    expect(Directionality.of(tester.element(find.byKey(const Key('right_panel_dock')))), TextDirection.rtl);
    final addRect = tester.getRect(find.byKey(const Key('right_panel_add_tab_btn')));
    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    expect(
      addRect.right,
      lessThanOrEqualTo(stripRect.left + 1),
      reason: 'the plus menu stands after the last tab, which is the leftmost one in RTL',
    );
  });

  test('the toggle edge inset follows the sidebar chrome', () {
    expect(RightPanelToggleButton.edgeInset(isRtl: false, isMacOS: true), SidebarBreakpoints.topRowPlainInset);
    expect(
      RightPanelToggleButton.edgeInset(isRtl: true, isMacOS: true),
      SidebarBreakpoints.macOSTrafficLightsLeadingInset,
    );
    expect(RightPanelToggleButton.edgeInset(isRtl: true, isMacOS: false), 8);
  });

  testWidgets('many tabs scroll inside the strip while the plus stays fixed and visible', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    for (var index = 0; index < 12; index++) {
      controller.open(RightPanelTab.file('file_$index.dart'));
    }

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());
    await tester.pumpAndSettle();

    final strip = find.byKey(const Key('right_panel_tab_strip'));
    final addRect = tester.getRect(find.byKey(const Key('right_panel_add_tab_btn')));
    final dockRect = tester.getRect(find.byKey(const Key('right_panel_dock')));
    expect(addRect.right, lessThanOrEqualTo(dockRect.right), reason: 'the plus never leaves the dock');
    expect(
      addRect.left,
      greaterThanOrEqualTo(tester.getRect(strip).right - 1),
      reason: 'the plus stays at the strip end while the tabs scroll under it',
    );

    final scrollable = tester.state<ScrollableState>(find.descendant(of: strip, matching: find.byType(Scrollable)));
    expect(scrollable.position.maxScrollExtent, greaterThan(0), reason: 'the tabs overflow and scroll');

    await tester.drag(strip, const Offset(300, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(find.byKey(const Key('right_panel_add_tab_btn'))), addRect, reason: 'only the tabs scroll');
  });

  testWidgets('tab hover and press paint the visible pill, never ink outside it', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('a'));
    controller.open(RightPanelTab.file('b'));

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());

    Color? pillColor() {
      final pill = tester.widget<AnimatedContainer>(find.byKey(const Key('right_panel_tab_pill_a')));
      return (pill.decoration as BoxDecoration?)?.color;
    }

    expect(pillColor(), Colors.transparent);
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(gesture.removePointer);
    final center = tester.getCenter(find.byKey(const Key('right_panel_tab_a')));
    await gesture.addPointer(location: center);
    await tester.pump();
    final hovered = pillColor();
    expect(hovered, isNot(Colors.transparent), reason: 'hover is painted by the pill');

    await gesture.down(center);
    await tester.pump();
    final pressed = pillColor();
    expect(pressed!.a, greaterThan(hovered!.a), reason: 'press is a stronger pill tint');
    await gesture.up();
    await tester.pump();
    // Releasing taps the tab, so it becomes active and drops the pressed tint.
    expect(pillColor(), isNot(pressed), reason: 'release clears the pressed tint');

    // The controls carry no ink of their own: everything seen is the pill.
    final tabInk = tester.widget<InkWell>(find.byKey(const Key('right_panel_tab_a')));
    expect(tabInk.hoverColor, Colors.transparent);
    expect(tabInk.highlightColor, Colors.transparent);
    expect(tabInk.splashFactory, NoSplash.splashFactory);
    final closeButton = tester.widget<IconButton>(find.byKey(const Key('right_panel_tab_close_a')));
    expect(closeButton.style?.overlayColor?.resolve(<WidgetState>{}), Colors.transparent);
  });

  testWidgets('dock plus menu hides Background tasks without the Agent capability', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    await pumpHost(
      tester,
      controller: controller,
      registry: buildTestRightPanelRegistry(),
      backgroundCapable: false,
    );

    await tester.tap(find.byKey(const Key('right_panel_add_tab_btn')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('right_panel_add_backgroundTasks')), findsNothing);
    expect(find.byKey(const Key('right_panel_add_conversationDetails')), findsOneWidget);
    expect(find.byKey(const Key('right_panel_add_files')), findsOneWidget);
  });

  testWidgets('dock plus menu offers Background tasks third with the Agent capability', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());
    await pumpHost(
      tester,
      controller: controller,
      registry: buildTestRightPanelRegistry(),
      backgroundCapable: true,
    );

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
}
