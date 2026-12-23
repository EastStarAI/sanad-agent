import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_host.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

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
    backgroundCapable == null
        ? app
        : withRightPanelMenuScopes(
            app,
            deviceId: 'device-1',
            backgroundCapable: backgroundCapable,
          ),
  );
}

void main() {
  testWidgets('renders the active tab body and closes the panel from its header', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());

    expect(find.byKey(const Key('right_panel_dock')), findsOneWidget);
    expect(find.text('details body'), findsOneWidget);
    expect(find.byKey(const Key('right_panel_tab_conversationDetails')), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_close_btn')));
    await tester.pump();
    expect(controller.isOpen, isFalse);
    expect(controller.tabs, hasLength(1), reason: 'closing the panel keeps its tabs');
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

  testWidgets('dock uses a 36 px single header row without title and selects short tab center', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(RightPanelTab.file('a'));
    controller.open(RightPanelTab.file('b'));

    await pumpHost(tester, controller: controller, registry: buildTestRightPanelRegistry());

    expect(find.text('Panel'), findsNothing);
    expect(find.byKey(const Key('right_panel_add_tab_btn')), findsOneWidget);
    expect(tester.getSize(find.byKey(const Key('right_panel_tab_strip'))).height, 36);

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

  testWidgets('dock plus menu sits at the start edge in RTL and mirrors close at end', (tester) async {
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
    final closeRect = tester.getRect(find.byKey(const Key('right_panel_close_btn')));
    expect(addRect.left, greaterThanOrEqualTo(stripRect.right - 1));
    expect(closeRect.right, lessThanOrEqualTo(stripRect.left + 1));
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
