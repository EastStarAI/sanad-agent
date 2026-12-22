import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_host.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

RightPanelTabRegistry buildRegistry() {
  return RightPanelTabRegistry()
    ..register(
      RightPanelTabKind.conversationDetails,
      builder: (context, tab) => const Text('details body'),
      label: (context, tab) => 'Details',
    )
    ..register(
      RightPanelTabKind.file,
      builder: (context, tab) => Text('file body ${tab.id}'),
      label: (context, tab) => tab.id,
    );
}

Future<void> pumpHost(
  WidgetTester tester, {
  required RightPanelController controller,
  required RightPanelTabRegistry registry,
  double width = 380,
  Locale locale = const Locale('en'),
}) {
  return tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Align(
          alignment: AlignmentDirectional.centerStart,
          child: RightPanelHost(width: width, controller: controller, registry: registry),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('renders the active tab body and closes the panel from its header', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpHost(tester, controller: controller, registry: buildRegistry());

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

    await pumpHost(tester, controller: controller, registry: buildRegistry());
    expect(find.text('file body lib/b.dart'), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_tab_lib/a.dart')));
    await tester.pump();
    expect(find.text('file body lib/a.dart'), findsOneWidget);

    await tester.tap(find.byKey(const Key('right_panel_tab_close_lib/a.dart')));
    await tester.pump();
    expect(controller.tabs.map((tab) => tab.id), ['lib/b.dart']);
    expect(find.text('file body lib/b.dart'), findsOneWidget);
  });

  testWidgets('keeps the active strip item visible after opening many tabs', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    for (var index = 0; index < 12; index++) {
      controller.open(RightPanelTab.file('file_$index.dart'));
    }

    await pumpHost(tester, controller: controller, registry: buildRegistry());
    await tester.pumpAndSettle();

    final stripRect = tester.getRect(find.byKey(const Key('right_panel_tab_strip')));
    final activeRect = tester.getRect(find.byKey(const Key('right_panel_tab_file_11.dart')));
    expect(activeRect.left, greaterThanOrEqualTo(stripRect.left - 1));
    expect(activeRect.right, lessThanOrEqualTo(stripRect.right + 1));
  });

  testWidgets('renders the Arabic panel copy right to left', (tester) async {
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    controller.open(const RightPanelTab.conversationDetails());

    await pumpHost(
      tester,
      controller: controller,
      registry: buildRegistry(),
      locale: const Locale('ar'),
    );

    expect(find.text('اللوحة'), findsOneWidget);
    expect(Directionality.of(tester.element(find.byKey(const Key('right_panel_dock')))), TextDirection.rtl);
  });
}
