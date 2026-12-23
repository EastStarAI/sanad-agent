import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/file_tool_tile.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  testWidgets('at 390x844 a row opens the sheet full height with the file active, and Back keeps the tab', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    final panel = RightPanelController();
    addTearDown(panel.dispose);
    final registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.file,
        builder: (context, tab) => Text('viewer ${tab.id}'),
        label: (context, tab) => tab.id,
      );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: RightPanelSheetHost(
          controller: panel,
          registry: registry,
          enabled: true,
          child: Scaffold(
            body: FileToolTile(
              event: _readEvent('/repo/lib/a.dart'),
              onOpenFile: (path) => panel.open(RightPanelTab.file(path)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(Directionality.of(tester.element(find.byType(FileToolTile))), TextDirection.rtl);
    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);

    final openButton = find.byKey(const Key('file_tool_open_btn'));
    expect(tester.getSize(openButton).height, greaterThanOrEqualTo(48));
    expect(tester.widget<SelectableText>(find.byType(SelectableText).first).textDirection, TextDirection.ltr);

    await tester.tap(openButton);
    await tester.pumpAndSettle();

    expect(panel.isOpen, isTrue);
    expect(panel.activeTab, RightPanelTab.file('/repo/lib/a.dart'));
    expect(find.text('viewer /repo/lib/a.dart'), findsOneWidget);
    expect(find.byType(FileToolTile), findsOneWidget, reason: 'the conversation stays behind the sheet');
    final sheetBox = tester.widget<ConstrainedBox>(
      find.ancestor(of: find.byKey(const Key('right_panel_sheet')), matching: find.byType(ConstrainedBox)).first,
    );
    expect(sheetBox.constraints.maxHeight, 844, reason: 'a file tab opens the sheet at full height');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('right_panel_sheet')), findsNothing);
    expect(panel.isOpen, isFalse);
    expect(panel.tabs, [RightPanelTab.file('/repo/lib/a.dart')], reason: 'a dismiss keeps the tabs');
  });
}

CanonicalEvent _readEvent(String path) => CanonicalEvent(
  id: 'file_read-$path',
  kind: EventKind.toolCall,
  timestamp: DateTime.utc(2026, 12, 15),
  tool: {
    'name': 'file_read',
    'input': {'path': path},
    'output': jsonEncode({
      'type': 'text',
      'file': {'content': 'x'},
    }),
  },
);
