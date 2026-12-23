import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart';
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

  testWidgets('agentAdvertisesBackgroundTools throws instead of returning false when scope is missing', (tester) async {
    Object? caught;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            try {
              agentAdvertisesBackgroundTools(context);
            } on Object catch (error) {
              caught = error;
            }
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    expect(caught, isA<ProviderNotFoundException>());
  });
}
