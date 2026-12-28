import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  testWidgets('permission suspension replaces the running spinner with a shield', (
    tester,
  ) async {
    await pumpEvent(
      tester,
      toolName: 'mcp__context7__resolve-library-id',
      waitingIndicator: ToolWaitingIndicator.permission,
    );

    expect(find.byKey(const Key('tool_waiting_permission_icon')), findsOneWidget);
    expect(find.byKey(const Key('tool_running_progress_indicator')), findsNothing);
  });

  testWidgets('clarifying question running tool row remains hidden', (
    tester,
  ) async {
    await pumpEvent(
      tester,
      toolName: 'system_ask_user',
      waitingIndicator: ToolWaitingIndicator.question,
    );

    expect(find.byKey(const Key('tool_waiting_question_icon')), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Ask'), findsNothing);
  });

  testWidgets('ordinary running tools retain the progress indicator', (tester) async {
    await pumpEvent(
      tester,
      toolName: 'web_search',
      waitingIndicator: ToolWaitingIndicator.none,
    );

    expect(find.byKey(const Key('tool_running_progress_indicator')), findsOneWidget);
    expect(find.byKey(const Key('tool_waiting_permission_icon')), findsNothing);
  });

  group('a moved interactive row waits from its background block', () {
    testWidgets('the secret tool waits for the user, not the model notice', (
      tester,
    ) async {
      await pumpMovedEvent(tester, toolName: 'system_request_secret');

      expect(find.byKey(const Key('moved_tool_waiting')), findsOneWidget);
      expect(find.text('Waiting for your answer'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
    });

    testWidgets('a system_secrets request keeps the secret form row and wait', (
      tester,
    ) async {
      await pumpMovedEvent(
        tester,
        toolName: 'system_secrets',
        input: const {
          'action': 'request',
          'reason': 'connect',
          'fields': [
            {'name': 'DEMO_TOKEN', 'label': 'Token'},
          ],
        },
      );

      expect(find.byKey(const Key('moved_tool_waiting')), findsOneWidget);
      expect(find.text('Waiting for your answer'), findsOneWidget);
      expect(
        find.textContaining('System Request Secret', findRichText: true),
        findsOneWidget,
      );
    });

    testWidgets('secret list, save and delete rows read as their actions', (
      tester,
    ) async {
      for (final (action, title) in const [
        ('list', 'List Secrets'),
        ('save', 'Save Secret'),
        ('delete', 'Delete Secret'),
      ]) {
        await pumpMovedEvent(
          tester,
          toolName: 'system_secrets',
          input: {'action': action},
        );
        expect(
          find.textContaining(title, findRichText: true),
          findsOneWidget,
          reason: action,
        );
        expect(
          find.textContaining('System Secrets', findRichText: true),
          findsNothing,
          reason: action,
        );
      }
    });

    testWidgets('a permission wait says so in Arabic', (tester) async {
      await pumpMovedEvent(
        tester,
        toolName: 'shell_execute',
        locale: const Locale('ar'),
      );

      expect(find.text('بانتظار الإذن'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
    });

    testWidgets('a running moved row keeps its own tile', (tester) async {
      await pumpMovedEvent(
        tester,
        toolName: 'shell_execute',
        state: 'running',
        expanded: true,
      );

      expect(find.byKey(const Key('moved_tool_waiting')), findsNothing);
      expect(find.byType(TerminalToolTile), findsOneWidget);
    });

    testWidgets('a moved shell row keeps its partial output and never the notice', (
      tester,
    ) async {
      await pumpMovedEvent(
        tester,
        toolName: 'shell_execute',
        state: 'running',
        expanded: true,
        output: 'partial line\nStill running in the background as task task-1. '
            'The result will arrive in this conversation by itself.',
      );

      expect(find.textContaining('partial line'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
    });

    testWidgets('a settled moved secret row hides the notice', (tester) async {
      await pumpMovedEvent(
        tester,
        toolName: 'system_request_secret',
        state: 'done',
        expanded: true,
      );

      expect(find.textContaining('Still running in the background'), findsNothing);
    });
  });
}

Future<void> pumpMovedEvent(
  WidgetTester tester, {
  required String toolName,
  String state = 'awaiting_user',
  Locale locale = const Locale('en'),
  bool expanded = false,
  String output = 'Still running in the background as task task-1.',
  Map<String, dynamic> input = const {'query': 'test'},
}) {
  return tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: EventTile(
          isExpanded: expanded ? true : null,
          event: CanonicalEvent(
            id: 'tool-moved',
            kind: EventKind.toolCall,
            status: EventStatus.done,
            timestamp: DateTime(2026),
            toolCallId: 'call-1',
            metadata: {
              'background': {'state': state, 'task_id': 'task-1'},
            },
            tool: {
              'name': toolName,
              'input': input,
              'output': output,
            },
          ),
        ),
      ),
    ),
  );
}

Future<void> pumpEvent(
  WidgetTester tester, {
  required String toolName,
  required ToolWaitingIndicator waitingIndicator,
}) {
  return tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: EventTile(
          event: CanonicalEvent(
            id: 'tool-event',
            kind: EventKind.toolCall,
            timestamp: DateTime(2026),
            status: EventStatus.running,
            tool: {
              'name': toolName,
              'input': const {'query': 'test'},
            },
          ),
          waitingIndicator: waitingIndicator,
        ),
      ),
    ),
  );
}
