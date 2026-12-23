import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_app_bar_action.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

CanonicalEvent movedCall() => CanonicalEvent(
  id: 'tool-background-1',
  kind: EventKind.toolCall,
  status: EventStatus.done,
  timestamp: DateTime.utc(2026, 1, 1, 12),
  toolCallId: 'call-1',
  tool: {
    'name': 'shell_execute',
    'input': {'command': 'sleep 10'},
    'output': 'partial',
  },
  metadata: {
    'background': {
      'state': 'running',
      'task_id': 'task-1',
      'moved_at': '2026-01-01T12:00:30.000Z',
    },
  },
);

void main() {
  Widget rowHost({
    required bool capable,
    VoidCallback? openBackgroundTasks,
    void Function(String)? onCancel,
  }) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: RightPanelOpenIntent(
        openFile: null,
        openBackgroundTasks: openBackgroundTasks,
        child: BackgroundToolControlsScope(
          backgroundCapableTools: capable ? const {'shell_execute'} : const {},
          onSendToBackground: (id) async {},
          onCancelToolCall: (id) async => onCancel?.call(id),
          child: EventTile(event: movedCall()),
        ),
      ),
    ),
  );

  testWidgets('the tool row of a background task opens the tab and keeps its x', (tester) async {
    var opened = 0;
    final cancelled = <String>[];
    await tester.pumpWidget(
      rowHost(
        capable: true,
        openBackgroundTasks: () => opened++,
        onCancel: cancelled.add,
      ),
    );

    expect(find.byKey(const Key('tool_open_background_tasks_call-1')), findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsOneWidget);

    await tester.tap(find.byKey(const Key('tool_open_background_tasks_call-1')));
    await tester.pump();
    expect(opened, 1);

    await tester.tap(find.byKey(const Key('tool_cancel_call_call-1')));
    await tester.pump();
    expect(cancelled, ['call-1']);
  });

  testWidgets('no entry on an Agent without the capability or without a panel', (tester) async {
    await tester.pumpWidget(
      rowHost(capable: false, openBackgroundTasks: () {}),
    );
    expect(find.byKey(const Key('tool_open_background_tasks_call-1')), findsNothing);

    await tester.pumpWidget(rowHost(capable: true));
    expect(find.byKey(const Key('tool_open_background_tasks_call-1')), findsNothing);
  });

  testWidgets('the panel action offers Background tasks only when the Agent has it', (tester) async {
    Future<RightPanelController> pumpAction({required bool available}) async {
      final panel = RightPanelController();
      addTearDown(panel.dispose);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: RightPanelAppBarAction(
              controller: panel,
              backgroundTasksAvailable: available,
            ),
          ),
        ),
      );
      await tester.tap(find.byKey(const Key('right_panel_open_btn')));
      await tester.pump();
      return panel;
    }

    final withoutCapability = await pumpAction(available: false);
    expect(
      withoutCapability.tabs.map((tab) => tab.kind),
      isNot(contains(RightPanelTabKind.backgroundTasks)),
    );

    final withCapability = await pumpAction(available: true);
    expect(
      withCapability.tabs.map((tab) => tab.kind),
      contains(RightPanelTabKind.backgroundTasks),
    );
  });
}
