import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/canonical_timeline_reconciler.dart';
import 'package:sanad_client/features/conversations/domain/stores/conversation_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/user_message_tile.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/format_utils.dart';
import 'package:sanad_client/utils/toast_utils.dart';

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

  Widget tileHost(
    CanonicalEvent event, {
    Locale locale = const Locale('en'),
    TextDirection direction = TextDirection.ltr,
    VoidCallback? openBackgroundTasks,
    bool capable = true,
  }) => MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: Directionality(
        textDirection: direction,
        child: RightPanelOpenIntent(
          openFile: null,
          openBackgroundTasks: openBackgroundTasks,
          child: BackgroundToolControlsScope(
            backgroundCapableTools: capable ? const {'shell_execute'} : const {},
            onSendToBackground: (id) async {},
            onCancelToolCall: (id) async {},
            child: TerminalToolTile(event: event),
          ),
        ),
      ),
    ),
  );

  CanonicalEvent movedCommand({String state = 'running', String output = ''}) => CanonicalEvent(
    id: 'tool-moved-1',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    text: '',
    timestamp: DateTime.utc(2026, 1, 1, 12),
    toolCallId: 'call-1',
    tool: {
      'name': 'shell_execute',
      'input': {'command': 'sleep 10', 'description': 'Wait briefly'},
      'output': output,
    },
    metadata: {
      'background': {
        'state': state,
        'task_id': 'task-1',
        'moved_at': '2026-01-01T12:00:30.000Z',
      },
    },
  );

  testWidgets('plain JSON and wrapped JSON both remain readable terminal output', (tester) async {
    const json = '{"ready":true}';
    for (final output in [json, jsonEncode({'output': json, 'duration_ms': 10, 'exit_code': 0})]) {
      await tester.pumpWidget(tileHost(movedCommand(state: 'done', output: output)));
      expect(find.text(json), findsOneWidget);
    }
  });

  testWidgets('a moved terminal body shows its state and an inline link, with earlier output above', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      tileHost(movedCommand(output: 'partial output'), openBackgroundTasks: () => opened++),
    );

    expect(find.text('partial output'), findsOneWidget);
    expect(find.text('No output returned.'), findsNothing);
    expect(find.text('Running in the background'), findsOneWidget);
    final link = find.text('Open background tasks');
    expect(link, findsOneWidget);
    expect(
      tester.widget<Text>(link).style?.decoration,
      TextDecoration.underline,
    );
    final statusCenter = tester.getCenter(find.text('Running in the background'));
    final linkCenter = tester.getCenter(link);
    expect(linkCenter.dy, closeTo(statusCenter.dy, 1));
    expect(linkCenter.dx, greaterThan(statusCenter.dx));

    await tester.tap(link);
    await tester.pump();
    expect(opened, 1);

    await tester.pumpWidget(
      tileHost(movedCommand(state: 'delivered', output: 'partial output'), openBackgroundTasks: () => opened++),
    );
    expect(find.text('Finished in the background'), findsOneWidget);
    expect(find.text('Running in the background'), findsNothing);
    expect(find.text('Open background tasks'), findsOneWidget);
  });

  testWidgets('a moved terminal keeps the outcome word for cancelled, timed out and interrupted tasks', (tester) async {
    for (final (state, label) in const [
      ('cancelled', 'Background task cancelled'),
      ('timedOut', 'Background task timed out'),
      ('interrupted', 'Background task interrupted'),
    ]) {
      await tester.pumpWidget(
        tileHost(movedCommand(state: state), openBackgroundTasks: () {}),
      );
      expect(find.text(label), findsOneWidget, reason: state);
      expect(find.text('Open background tasks'), findsOneWidget, reason: state);
    }
  });

  testWidgets('a moved terminal without a reachable panel shows only its state line', (tester) async {
    await tester.pumpWidget(tileHost(movedCommand()));
    expect(find.text('Running in the background'), findsOneWidget);
    expect(find.text('Open background tasks'), findsNothing);

    await tester.pumpWidget(
      tileHost(movedCommand(), capable: false, openBackgroundTasks: () {}),
    );
    expect(find.text('Running in the background'), findsOneWidget);
    expect(find.text('Open background tasks'), findsNothing);
  });

  testWidgets('the moved terminal state line is Arabic and RTL at 360 px', (tester) async {
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    var opened = 0;

    await tester.pumpWidget(
      tileHost(
        movedCommand(output: 'partial output'),
        locale: const Locale('ar'),
        direction: TextDirection.rtl,
        openBackgroundTasks: () => opened++,
      ),
    );
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.text('يعمل في الخلفية'), findsOneWidget);
    final link = find.text('فتح مهام الخلفية');
    expect(link, findsOneWidget);
    expect(Directionality.of(tester.element(link)), TextDirection.rtl);
    await tester.tap(link);
    expect(opened, 1);
  });

  Widget host(
    CanonicalEvent event, {
    Set<String> tools = const {'shell_execute'},
    void Function(String)? onSend,
    void Function(String)? onCancel,
    VoidCallback? openBackgroundTasks,
    bool failSend = false,
  }) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: RightPanelOpenIntent(
        openFile: (_) {},
        openBackgroundTasks: openBackgroundTasks,
        child: BackgroundToolControlsScope(
          backgroundCapableTools: tools,
          onSendToBackground: (id) async {
            if (failSend) throw StateError('The Agent is not reachable; the request was not sent.');
            onSend?.call(id);
          },
          onCancelToolCall: (id) async => onCancel?.call(id),
          child: EventTile(event: event),
        ),
      ),
    ),
  );

  testWidgets('an awaiting moved shell call says Waiting for you when opened, with the link', (tester) async {
    var opened = 0;
    await tester.pumpWidget(
      host(movedCommand(state: 'awaiting_user'), openBackgroundTasks: () => opened++),
    );
    expect(find.text('Waiting for you'), findsNothing);
    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
    expect(find.text('Waiting for you'), findsOneWidget);
    expect(find.text('Running in the background'), findsNothing);
    await tester.tap(find.text('Open background tasks'));
    expect(opened, 1);
  });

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

  testWidgets('a foreground running call shows only the layers send control', (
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

    final sendFinder = find.byKey(const Key('tool_send_to_background_call-1'));
    expect(sendFinder, findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    final sendIcon = tester.widget<Icon>(
      find.descendant(of: sendFinder, matching: find.byType(Icon)),
    );
    expect(sendIcon.icon, Icons.layers_outlined);
    expect(sendIcon.size, ConversationActionStyle.iconSize);

    await tester.tap(sendFinder);
    await tester.pump();

    expect(sent, ['call-1']);
    expect(cancelled, isEmpty);
    expect(
      find.byKey(const Key('tool_running_progress_indicator')),
      findsOneWidget,
    );
  });

  testWidgets('a send to background that was not sent says so and keeps the row', (
    tester,
  ) async {
    final shown = <String>[];
    ToastUtils.debugOnShowError = shown.add;
    addTearDown(() => ToastUtils.debugOnShowError = null);

    await tester.pumpWidget(host(runningEvent(), failSend: true));
    await tester.tap(find.byKey(const Key('tool_send_to_background_call-1')));
    await tester.pump();

    expect(shown, [lookupAppLocalizations(const Locale('en')).backgroundTasksActionNotSent]);
    expect(
      find.byKey(const Key('tool_send_to_background_call-1')),
      findsOneWidget,
      reason: 'an unsent request changes nothing, so the control stays',
    );

    // Let the toast expire so no timer outlives the disposed tree.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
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

  testWidgets('a settled task keeps the panel entry but drops the x', (tester) async {
    var opened = 0;
    final event = CanonicalEvent(
      id: 'tool-background-1',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      text: '',
      timestamp: DateTime(2026, 1, 1, 12),
      toolCallId: 'call-1',
      metadata: {
        'background': {
          'state': 'done',
          'task_id': 'task-1',
          'moved_at': '2026-01-01T12:00:30.000Z',
        },
      },
      tool: {
        'name': 'shell_execute',
        'input': {'command': 'sleep 10'},
        'output': 'done',
      },
    );

    await tester.pumpWidget(host(event, openBackgroundTasks: () => opened++));

    await tester.tap(find.byKey(const Key('tool_open_background_tasks_call-1')));
    expect(opened, 1);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
  });

  testWidgets('background row shows only the layers mark in English and Arabic RTL', (tester) async {
    final movedAt = DateTime.utc(2026, 12, 23, 10, 0, 30);
    final event = CanonicalEvent(
      id: 'tool-bg-badge',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      text: '',
      timestamp: movedAt,
      toolCallId: 'call-bg',
      metadata: {
        'background': {
          'state': 'running',
          'task_id': 'task-12345678-abcd',
          'moved_at': movedAt.toIso8601String(),
        },
      },
      tool: {
        'name': 'shell_execute',
        'input': {'command': 'sleep 30'},
        'output': 'Still running in the background as task task-12345678-abcd.',
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: EventTile(event: event)),
      ),
    );
    expect(find.byKey(const Key('tool_background_mark_task-12345678-abcd')), findsOneWidget);
    expect(find.byIcon(Icons.layers), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    expect(find.byTooltip('Background'), findsOneWidget);
    expect(find.textContaining('Background'), findsNothing);
    expect(find.byKey(const Key('tool_background_task_id_task-12345678-abcd')), findsNothing);
    expect(find.textContaining('task-123'), findsNothing);
    expect(find.byKey(const Key('tool_background_moved_at_task-12345678-abcd')), findsNothing);

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(body: EventTile(event: event)),
        ),
      ),
    );
    expect(find.byTooltip('في الخلفية'), findsOneWidget);
    expect(find.textContaining('task-123'), findsNothing);
  });

  testWidgets('a background result settles the opened first row live and from reloaded history', (
    tester,
  ) async {
    final mapper = UnifiedDeviceMapper();
    final movedAt = '2026-12-23T10:00:30.000Z';
    final liveFirst = CanonicalTimelineReconciler.fold([
      mapper.mapLiveEvent({
        'event': 'tool_use',
        'payload': {
          'session_id': 's1',
          'tool_call_id': 'call-bg',
          'tool': 'shell_execute',
          'input': {'command': 'echo done'},
          'status': 'running',
          'timestamp': '2026-12-23T10:00:00.000Z',
        },
      })!,
      mapper.mapLiveEvent({
        'event': 'tool_result',
        'payload': {
          'session_id': 's1',
          'tool_call_id': 'call-bg',
          'tool': 'shell_execute',
          'output': 'Still running in the background as task task-99.',
          'status': 'done',
          'isError': false,
          'timestamp': movedAt,
          'background': {
            'state': 'running',
            'task_id': 'task-99',
            'moved_at': movedAt,
          },
        },
      })!,
    ]);
    final liveSecond = mapper.mapLiveEvent({
      'event': 'background_result',
      'payload': {
        'session_id': 's1',
        'content': 'Background task task-99 finished.\nOutput:\ndone',
        'timestamp': '2026-12-23T10:01:00.000Z',
        'message_id': 'background:task-99',
        'origin_kind': 'background_result',
        'background_task_id': 'task-99',
        'background_task_status': 'done',
        'metadata': {
          'message_id': 'background:task-99',
          'origin_kind': 'background_result',
          'background_task_id': 'task-99',
          'background_task_status': 'done',
        },
      },
    })!;

    Widget buildList(List<CanonicalEvent> events, {Locale locale = const Locale('en')}) {
      final items = projectConversationTimeline(events);
      return MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: BackgroundToolControlsScope(
            backgroundCapableTools: const {'shell_execute'},
            onSendToBackground: (_) async {},
            onCancelToolCall: (_) async {},
            child: Column(
              children: [
                for (final item in items)
                  if (item.isToolGroup)
                    for (final event in item.events)
                      EventTile(key: ValueKey(event.id), event: event, isExpanded: event.background != null ? true : null)
                  else
                    EventTile(key: ValueKey(item.id), event: item.event, isExpanded: item.event.background != null ? true : null),
              ],
            ),
          ),
        ),
      );
    }

    // First row alone: its task still runs, so the stop control is there.
    final liveState = ConversationState();
    for (final event in liveFirst) {
      liveState.apply(event);
    }
    await tester.pumpWidget(buildList(liveState.events));
    expect(find.byKey(const Key('tool_background_mark_task-99')), findsOneWidget);
    expect(find.byKey(const Key('tool_background_task_id_task-99')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-bg')), findsOneWidget);
    expect(find.byType(UserMessageTile), findsNothing);
    expect(find.text('Running in the background'), findsOneWidget);

    // Second row arrives: the first row keeps its mark but a finished task has
    // no stop control, live as after a reload.
    liveState.apply(liveSecond);
    await tester.pumpWidget(buildList(liveState.events));
    expect(find.byType(UserMessageTile), findsNothing);
    expect(find.byKey(const Key('background-result-event-task-99')), findsNothing);
    expect(find.text('Background task finished'), findsNothing);
    expect(find.byKey(const Key('tool_background_mark_task-99')), findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-bg')), findsNothing);

    // The finished tool appears again as the same ordinary tool row, with its
    // own expandable output.
    final secondRow = find.byKey(const ValueKey('background:task-99:result'));
    expect(secondRow, findsOneWidget);
    expect(find.text('Running in the background'), findsNothing);
    expect(find.text('Finished in the background'), findsOneWidget);
    expect(find.byType(TerminalToolTile), findsOneWidget);
    await tester.tap(find.descendant(of: secondRow, matching: find.byType(InkWell)).first);
    await tester.pumpAndSettle();
    expect(find.byType(TerminalToolTile), findsNWidgets(2));
    expect(find.text('done'), findsOneWidget);

    // Reloaded history produces the exact same two rendered rows.
    final reloaded = CanonicalTimelineReconciler.fold(
      mapper.mapHistory([
        {
          'id': 'h1',
          'event_id': 'h1',
          'session_id': 's1',
          'type': 'tool_use',
          'tool_call_id': 'call-bg',
          'tool': 'shell_execute',
          'input': {'command': 'echo done'},
          'status': 'done',
          'created_at': '2026-12-23T10:00:00.000Z',
        },
        {
          'id': 'h2',
          'event_id': 'h2',
          'session_id': 's1',
          'type': 'tool_result',
          'tool_call_id': 'call-bg',
          'tool': 'shell_execute',
          'output': 'Still running in the background as task task-99.',
          'status': 'done',
          'isError': false,
          'background': {
            'state': 'delivered',
            'task_id': 'task-99',
            'moved_at': movedAt,
          },
          'created_at': movedAt,
        },
        {
          'id': 'h3',
          'event_id': 'h3',
          'session_id': 's1',
          'type': 'background_result',
          'content': 'Background task task-99 finished.\nOutput:\ndone',
          'created_at': '2026-12-23T10:01:00.000Z',
          'message_id': 'background:task-99',
          'metadata': {
            'message_id': 'background:task-99',
            'origin_kind': 'background_result',
            'background_task_id': 'task-99',
            'background_task_status': 'done',
          },
        },
      ]),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(buildList(reloaded));
    expect(find.text('Running in the background'), findsNothing);
    expect(find.text('Finished in the background'), findsOneWidget);
    expect(find.byType(UserMessageTile), findsNothing);
    expect(find.byKey(const Key('tool_background_mark_task-99')), findsOneWidget);
    expect(find.byKey(const Key('tool_background_task_id_task-99')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-bg')), findsNothing);
    expect(find.byKey(const Key('background-result-event-task-99')), findsNothing);
    expect(find.text('Background task finished'), findsNothing);
    expect(find.byKey(const ValueKey('background:task-99:result')), findsOneWidget);

    // Arabic RTL system row and direct userMessage-kind guard.
    final rawMachineUserEvent = CanonicalEvent(
      id: 'background:task-ar',
      kind: EventKind.userMessage,
      status: EventStatus.error,
      text: 'Background task task-ar timed out.',
      timestamp: DateTime.utc(2026, 12, 23, 10, 2),
      metadata: {
        'message_id': 'background:task-ar',
        'origin_kind': 'background_result',
        'background_task_id': 'task-ar',
        'background_task_status': 'timed_out',
      },
    );
    await tester.pumpWidget(buildList([rawMachineUserEvent], locale: const Locale('ar')));
    expect(find.byType(UserMessageTile), findsNothing);
    expect(find.text('انتهت مهلة المهمة الخلفية'), findsOneWidget);
    expect(
      EventMetadataFormatter.timestampText(rawMachineUserEvent.timestamp, tester.element(find.byType(Scaffold))),
      isNotEmpty,
    );

    // The Agent's durable token for every terminal outcome has its own label.
    for (final entry in {
      'cancelled': 'Background task cancelled',
      'interrupted': 'Background task interrupted',
      'timedOut': 'Background task timed out',
    }.entries) {
      await tester.pumpWidget(
        buildList([
          CanonicalEvent(
            id: 'background:task-${entry.key}',
            kind: EventKind.informational,
            status: EventStatus.done,
            text: 'Background task ${entry.key}.',
            timestamp: DateTime.utc(2026, 12, 23, 10, 3),
            metadata: {
              'message_id': 'background:task-${entry.key}',
              'origin_kind': 'background_result',
              'background_task_id': 'task-${entry.key}',
              'background_task_status': entry.key,
            },
          ),
        ]),
      );
      expect(find.byType(UserMessageTile), findsNothing);
      expect(find.text(entry.value), findsOneWidget, reason: entry.key);
    }
  });
}
