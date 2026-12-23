import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';

void main() {
  testWidgets('displays static runtime duration in tool header when completed without decimal seconds', (tester) async {
    final event = CanonicalEvent(
      id: 'tool-completed-1',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      text: '',
      timestamp: DateTime(2026, 1, 1, 12, 0, 0),
      runtimeMs: 1450,
      tool: {
        'name': 'shell_execute',
        'input': jsonEncode({'command': 'ls -la', 'description': 'List directory contents'}),
        'output': 'file1.txt\nfile2.txt',
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EventTile(event: event),
        ),
      ),
    );

    expect(find.byKey(const Key('tool_header_runtime')), findsOneWidget);
    // 1450ms rounds to 1s without fractions
    expect(find.text('1s'), findsOneWidget);
    // Terminal body itself does not contain duplicate runtime
    expect(find.byKey(const Key('terminal_tool_runtime')), findsNothing);
  });

  testWidgets('displays subsecond decimal for fast tool under 1 second', (tester) async {
    final event = CanonicalEvent(
      id: 'tool-completed-fast',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      text: '',
      timestamp: DateTime(2026, 1, 1, 12, 0, 0),
      runtimeMs: 400,
      tool: {
        'name': 'shell_execute',
        'input': jsonEncode({'command': 'echo hi', 'description': 'Fast echo'}),
        'output': 'hi',
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: EventTile(event: event),
        ),
      ),
    );

    expect(find.byKey(const Key('tool_header_runtime')), findsOneWidget);
    expect(find.text('0.4s'), findsOneWidget);
  });

  testWidgets('displays and updates running timer in tool header via ConversationClockScope without decimals', (
    tester,
  ) async {
    final startTime = DateTime(2026, 1, 1, 12, 0, 0);
    final clockNotifier = ValueNotifier<DateTime>(startTime.add(const Duration(seconds: 3)));

    final event = CanonicalEvent(
      id: 'tool-running-1',
      kind: EventKind.toolCall,
      status: EventStatus.running,
      text: '',
      timestamp: startTime,
      tool: {
        'name': 'shell_execute',
        'input': {'command': 'sleep 10', 'description': 'Running sleep'},
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationClockScope(
            clock: clockNotifier,
            child: EventTile(event: event),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('tool_header_timer')), findsOneWidget);
    expect(find.text('3s'), findsOneWidget);

    // Advance the central clock
    clockNotifier.value = startTime.add(const Duration(seconds: 8));
    await tester.pump();

    expect(find.text('8s'), findsOneWidget);
  });

  testWidgets('TerminalToolTile renders command and output cleanly', (tester) async {
    final event = CanonicalEvent(
      id: 'tool-clean-1',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      text: '',
      timestamp: DateTime(2026, 1, 1, 12, 0, 0),
      tool: {
        'name': 'shell_execute',
        'input': {'command': 'pwd'},
        'output': '/workspace',
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TerminalToolTile(event: event),
        ),
      ),
    );

    expect(find.text('pwd'), findsOneWidget);
    expect(find.text('/workspace'), findsOneWidget);
  });

  testWidgets('running tool header timer uses started_at from metadata when event timestamp differs', (tester) async {
    final sessionStartTime = DateTime(2026, 1, 1, 11, 0, 0); // 1 hour ago
    final toolStartedAt = DateTime(2026, 1, 1, 12, 0, 0); // 5 seconds ago
    final clockNotifier = ValueNotifier<DateTime>(toolStartedAt.add(const Duration(seconds: 5)));

    final event = CanonicalEvent(
      id: 'tool-running-started-at',
      kind: EventKind.toolCall,
      status: EventStatus.running,
      text: '',
      timestamp: sessionStartTime, // old synthetic baseTime
      metadata: {
        'started_at': toolStartedAt.toIso8601String(),
      },
      tool: {
        'name': 'shell_execute',
        'input': {'command': 'sleep 10'},
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ConversationClockScope(
            clock: clockNotifier,
            child: EventTile(event: event),
          ),
        ),
      ),
    );

    expect(find.byKey(const Key('tool_header_timer')), findsOneWidget);
    // Should display 5s from toolStartedAt, NOT 1h+ from sessionStartTime!
    expect(find.text('5s'), findsOneWidget);
  });

  Widget host(
    CanonicalEvent event, {
    Set<String> tools = const {'shell_execute'},
    void Function(String)? onSend,
    void Function(String)? onCancel,
  }) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: BackgroundToolControlsScope(
        backgroundCapableTools: tools,
        onSendToBackground: (id) async => onSend?.call(id),
        onCancelToolCall: (id) async => onCancel?.call(id),
        child: EventTile(event: event),
      ),
    ),
  );

  CanonicalEvent runningEvent({String tool = 'shell_execute'}) => CanonicalEvent(
    id: 'tool-background-1',
    kind: EventKind.toolCall,
    status: EventStatus.running,
    text: '',
    timestamp: DateTime(2026, 1, 1, 12),
    toolCallId: 'call-1',
    tool: {
      'name': tool,
      'input': {'command': 'sleep 10'},
    },
  );

  testWidgets('a running capable call shows both controls and sends one request each', (
    tester,
  ) async {
    final sent = <String>[];
    final cancelled = <String>[];

    await tester.pumpWidget(
      host(
        runningEvent(),
        onSend: sent.add,
        onCancel: cancelled.add,
      ),
    );

    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsOneWidget);
    final cancelIcon = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const Key('tool_cancel_call_call-1')),
        matching: find.byType(Icon),
      ),
    );
    expect(
      cancelIcon.size,
      ConversationActionStyle.iconSize,
      reason: 'the x shares the copy button action style',
    );

    await tester.tap(find.byKey(const Key('tool_send_to_background_call-1')));
    await tester.tap(find.byKey(const Key('tool_cancel_call_call-1')));
    await tester.pump();

    expect(sent, ['call-1']);
    expect(cancelled, ['call-1']);
    // No optimistic terminal state: the row is still the running call.
    expect(
      find.byKey(const Key('tool_running_progress_indicator')),
      findsOneWidget,
    );
  });

  testWidgets('controls stay hidden for an unsupported tool or an old Agent', (
    tester,
  ) async {
    await tester.pumpWidget(
      host(runningEvent(tool: 'read_file'), tools: {'shell_execute'}),
    );
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);

    await tester.pumpWidget(host(runningEvent(), tools: const {}));
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
  });

  testWidgets('a moved call keeps only the x while its task runs', (tester) async {
    final event = CanonicalEvent(
      id: 'tool-background-1',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      text: '',
      timestamp: DateTime(2026, 1, 1, 12),
      toolCallId: 'call-1',
      metadata: {
        'background': {
          'state': 'running',
          'task_id': 'task-1',
          'moved_at': '2026-01-01T12:00:30.000Z',
        },
      },
      tool: {
        'name': 'shell_execute',
        'input': {'command': 'sleep 10'},
        'output': 'partial',
      },
    );

    await tester.pumpWidget(host(event));

    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsOneWidget);
  });
}
