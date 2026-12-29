import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/background_task_source.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/background_task_source_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_tab_registry_composition.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab_host.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/fake_conversation_repository.dart';

CanonicalEvent movedCall({
  required String taskId,
  String? toolCallId,
  String state = 'running',
  String command = 'sleep 10',
  DateTime? at,
}) {
  final movedAt = at ?? DateTime.utc(2026, 1, 1, 12);
  return CanonicalEvent(
    id: 'tool-$taskId',
    kind: EventKind.toolCall,
    status: EventStatus.done,
    timestamp: movedAt,
    toolCallId: toolCallId,
    sessionId: 'session-1',
    tool: {
      'name': 'shell_execute',
      'input': {'command': command},
      'output': 'partial output',
    },
    metadata: {
      'background': {
        'state': state,
        'task_id': taskId,
        'moved_at': movedAt.toIso8601String(),
      },
    },
  );
}

CanonicalEvent resultEntry({
  required String taskId,
  required String status,
  String text = 'Background task finished.\nOutput:\nhello world',
  DateTime? at,
}) {
  return CanonicalEvent(
    id: 'result-$taskId',
    kind: EventKind.userMessage,
    status: EventStatus.done,
    text: text,
    timestamp: at ?? DateTime.utc(2026, 1, 1, 12, 5),
    metadata: {
      'origin_kind': 'background_result',
      'background_task_id': taskId,
      'background_task_status': status,
    },
  );
}

/// A pending user-interaction card exactly as the Agent sends it: the payload
/// already carries the tool call id.
DeviceSuspendedRequest pendingAskUser(String toolCallId) => DeviceSuspendedRequest.fromJson({
  'request_id': 'req-1',
  'session_id': 'session-1',
  'tool_call_id': toolCallId,
  'tool_name': 'ask_user',
  'permission_class': 'user_interaction',
  'scope': 'once',
  'tool_input': {
    'questions': [
      {'question': 'Continue?', 'options': <String>[]},
    ],
  },
});

/// A waiting request of each kind the conversation can show.
DeviceSuspendedRequest waitingRequest(String id, {String tool = 'shell_execute'}) => DeviceSuspendedRequest.fromJson({
  'request_id': id,
  'session_id': 'session-1',
  'tool_name': tool,
  'permission_class': 'shell_execution',
  'scope': 'once',
  'tool_input': tool == 'system_ask_user'
      ? {
          'questions': [
            {
              'question': 'Which mode?',
              'options': ['Fast', 'Safe'],
            },
          ],
        }
      : tool == DeviceSuspendedRequest.secretRequestToolName
      ? {
          'reason': 'Need a token',
          'fields': [
            {'name': 'TOKEN', 'label': 'API Token', 'masked': true, 'required': true},
          ],
        }
      : {'command': 'rm -rf build'},
  'tool': {'name': tool, 'display_name': tool},
});

void main() {
  late RightPanelController panel;
  late RightPanelTabRegistry registry;
  late List<String> cancelled;
  late List<String> skipped;
  late List<String> openedCards;
  late List<String> order;
  late bool cancelSucceeds;
  late bool skipSucceeds;
  var currentEvents = const <CanonicalEvent>[];
  var currentPending = const <DeviceSuspendedRequest>[];
  late _RecordingInputCubit inputCubit;

  setUp(() {
    panel = RightPanelController();
    cancelled = <String>[];
    skipped = <String>[];
    openedCards = <String>[];
    order = <String>[];
    inputCubit = _RecordingInputCubit();
    cancelSucceeds = true;
    skipSucceeds = true;
    registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.backgroundTasks,
        builder: (context, tab) => BackgroundTasksTab(
          view: BackgroundTasksView.fromState(
            currentEvents,
            pendingRequests: currentPending,
          ),
          onCancelTask: (id) async {
            cancelled.add(id);
            return cancelSucceeds;
          },
          onSkipRequest: (request) async {
            skipped.add(request.requestId);
            return skipSucceeds;
          },
          onOpenCard: (sessionId, requestId) {
            order.add('open:$requestId');
            openedCards.add('$sessionId:$requestId');
          },
          onDismissSheet: () => order.add('dismiss'),
        ),
        label: (context, tab) => AppLocalizations.of(context)!.rightPanelBackgroundTasksTabTitle,
      );
    panel.open(const RightPanelTab.backgroundTasks());
  });

  tearDown(() async {
    await inputCubit.close();
    panel.dispose();
  });

  Future<void> pumpSheet(
    WidgetTester tester, {
    List<CanonicalEvent> events = const [],
    List<DeviceSuspendedRequest> pending = const [],
    Locale locale = const Locale('en'),
    TextDirection direction = TextDirection.ltr,
    Size size = const Size(360, 800),
    ThemeData? theme,
  }) async {
    currentEvents = events;
    currentPending = pending;
    tester.view.devicePixelRatio = 1.0;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      BlocProvider<ConversationInputCubit>.value(
        value: inputCubit,
        child: MaterialApp(
          locale: locale,
          theme: theme,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Directionality(
            textDirection: direction,
            child: Scaffold(
              body: RightPanelSheet(controller: panel, registry: registry),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists each live task once with its state and stops exactly one', (tester) async {
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a', at: DateTime.utc(2026, 1, 1, 12, 1)),
        movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
      ],
    );

    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_task-b')), findsOneWidget);
    expect(_titleText(tester, 'task-a'), contains('Running: sleep 10'));
    expect(_titleText(tester, 'task-b'), contains('Running: sleep 10'));
    expect(_titleText(tester, 'task-a'), isNot(contains('shell_execute')));
    expect(find.byKey(const Key('background_task_id_task-a')), findsNothing);
    expect(find.byKey(const Key('background_task_mark_task-a')), findsNothing);
    expect(find.byKey(const Key('background_task_duration_task-a')), findsOneWidget);

    // A live task offers a stop glyph, not an x.
    expect(find.byKey(const Key('background_task_stop_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_stop_task-b')), findsOneWidget);
    expect(find.byType(ToolRowActionButton), findsNWidgets(2));
    expect(find.byType(AnimatedRotation), findsNWidgets(2));
    expect(find.byType(Divider), findsNothing);
    final stopIcon = tester.widget<Icon>(
      find.descendant(
        of: find.byKey(const Key('background_task_stop_task-a')),
        matching: find.byType(Icon),
      ),
    );
    expect(stopIcon.icon, Icons.stop_rounded);

    await tester.tap(find.byKey(const Key('background_task_stop_task-a')));
    await tester.pump();

    expect(cancelled, ['call-a']);
  });

  testWidgets('summary, inline section actions and grouped running rows match the sheet design', (tester) async {
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a', at: DateTime.utc(2026, 1, 1, 12, 1)),
        movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
      ],
      pending: [waitingRequest('req-wait')],
      size: const Size(800, 1200),
    );

    final title = find.text('Background tasks');
    final summary = find.byKey(const Key('background_tasks_summary'));
    expect(summary, findsOneWidget);
    expect(
      find.descendant(of: summary, matching: find.byIcon(Icons.layers)),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.sync_rounded), findsNothing);
    expect(tester.getTopLeft(summary).dy, greaterThan(tester.getTopLeft(title).dy));

    const skipActionKey = Key('background_tasks_skip_all');
    const stopActionKey = Key('background_tasks_stop_all');
    final waitingTitle = tester.getRect(
      find.byKey(ValueKey('background_tasks_section_title_$skipActionKey')),
    );
    final waitingCount = tester.getRect(
      find.byKey(ValueKey('background_tasks_section_count_$skipActionKey')),
    );
    final waitingAction = tester.getRect(find.byKey(skipActionKey));
    expect(waitingCount.left, greaterThan(waitingTitle.right - 0.5));
    expect(waitingAction.left - waitingCount.right, inInclusiveRange(0, 20), reason: 'Skip all follows the count');
    expect(waitingAction.left, lessThan(360 * 0.75), reason: 'the small action is not pushed to the far edge');

    final runningTitle = tester.getRect(
      find.byKey(ValueKey('background_tasks_section_title_$stopActionKey')),
    );
    final runningAction = tester.getRect(find.byKey(const Key('background_tasks_stop_all')));
    expect(find.text('Running (2)'), findsOneWidget);
    expect(runningAction.left - runningTitle.right, inInclusiveRange(0, 20), reason: 'Stop all follows the running title');

    expect(find.byKey(const Key('background_tasks_running_group')), findsNothing);
    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_task-b')), findsOneWidget);

    final stop = tester.getRect(find.byKey(const Key('background_task_stop_task-a')));
    await tester.tapAt(Offset(stop.center.dx, stop.top + 1));
    await tester.pump();
    expect(cancelled, ['call-a'], reason: 'the edge of the touch target stops the task');
  });

  testWidgets('the summary line shows one icon-and-text part per non-zero count', (tester) async {
    const summaryKey = Key('background_tasks_summary');
    const runningKey = Key('background_tasks_summary_running');
    const waitingKey = Key('background_tasks_summary_waiting');
    final running = agentTask('task-run', state: BackgroundTaskState.running);
    final waiting = agentTask('task-wait', state: BackgroundTaskState.awaitingUser);

    await pumpAgentTab(tester, view: agentView(live: [running]));
    expect(find.byKey(summaryKey), findsOneWidget);
    expect(find.byKey(runningKey), findsOneWidget);
    expect(find.byKey(waitingKey), findsNothing);
    expect(find.descendant(of: find.byKey(runningKey), matching: find.byIcon(Icons.layers)), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(runningKey), matching: find.text('1 running in the background')),
      findsOneWidget,
    );

    await pumpAgentTab(tester, view: agentView(live: [waiting]));
    expect(find.byKey(summaryKey), findsOneWidget);
    expect(find.byKey(runningKey), findsNothing);
    expect(find.byKey(waitingKey), findsOneWidget);
    expect(
      find.descendant(of: find.byKey(waitingKey), matching: find.byIcon(Icons.front_hand_outlined)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: find.byKey(waitingKey), matching: find.text('1 waiting for you')),
      findsOneWidget,
    );

    await pumpAgentTab(tester, view: agentView(live: [running, waiting]), size: const Size(800, 1200));
    expect(find.byKey(runningKey), findsOneWidget);
    expect(find.byKey(waitingKey), findsOneWidget);
    expect(find.text('1 running in the background, 1 waiting for you'), findsNothing);
    expect(
      tester.getRect(find.byKey(runningKey)).right,
      lessThan(tester.getRect(find.byKey(waitingKey)).left),
      reason: 'the running part comes first with a gap, no separator',
    );
    await pumpAgentTab(
      tester,
      view: agentView(live: [running, waiting]),
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
      size: const Size(800, 1200),
    );
    expect(
      tester.getRect(find.byKey(waitingKey)).right,
      lessThanOrEqualTo(tester.getRect(find.byKey(runningKey)).left),
      reason: 'RTL puts the waiting part first',
    );

    await pumpAgentTab(
      tester,
      view: agentView(finished: [agentTask('task-done', state: BackgroundTaskState.done)]),
    );
    expect(find.byKey(const Key('background_tasks_finished_section')), findsOneWidget);
    expect(find.byKey(summaryKey), findsNothing);
  });

  testWidgets('running Background tasks rows stay 28 high with or without Stop', (tester) async {
    await pumpSheet(tester, events: [
      movedCall(taskId: 'with-stop', toolCallId: 'call-with-stop'),
      movedCall(taskId: 'without-stop'),
    ]);
    expect(find.byKey(const Key('background_task_stop_with-stop')), findsOneWidget);
    expect(find.byKey(const Key('background_task_stop_without-stop')), findsNothing);
    expect(tester.getSize(find.byKey(const Key('background_task_with-stop'))).height, 28);
    expect(tester.getSize(find.byKey(const Key('background_task_without-stop'))).height, 28);
  });

  testWidgets('the panel disables the stop with an offline tooltip while the Agent is unavailable', (tester) async {
    final source = _NoFilesSource();
    final device = DeviceConfig(id: 'device-1', name: 'Mac', isOnline: false);
    final deviceCubit = _StubDeviceCubit(device);
    final sessionCubit = _StubSessionCubit(
      Session(
        id: 'session-1',
        title: 'Session',
        deviceId: 'device-1',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
      ),
    );
    final messagesCubit = _StubMessagesCubit([
      movedCall(taskId: 'task-a', toolCallId: 'call-a'),
    ]);
    addTearDown(() async {
      await deviceCubit.close();
      await sessionCubit.close();
      await messagesCubit.close();
    });
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    final composition = composeRightPanelTabRegistry(
      controller: controller,
      filesTreeController: FilesTreeController(source: source),
      fileViewerStore: FileViewerStore(source: source),
      onCancelBackgroundTask: (id) async {
        cancelled.add(id);
        return true;
      },
      onSkipWaitingRequest: (_) async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: sessionCubit),
            BlocProvider<DeviceCubit>.value(value: deviceCubit),
            BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
          ],
          child: Scaffold(
            body: Builder(
              builder: (context) => composition.build(
                context,
                const RightPanelTab.backgroundTasks(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final offline = tester.widget<IconButton>(
      find.byKey(const Key('background_task_stop_task-a')),
    );
    expect(offline.onPressed, isNull);
    expect(
      offline.tooltip,
      'Agent is offline. Stopping tasks is disabled until it reconnects.',
    );
    await tester.tap(find.byKey(const Key('background_task_stop_task-a')));
    await tester.pump();
    expect(cancelled, isEmpty);

    final stopAll = tester.widget<TextButton>(
      find.byKey(const Key('background_tasks_stop_all')),
    );
    expect(stopAll.onPressed, isNull, reason: 'bulk Stop is disabled offline');
    await tester.tap(find.byKey(const Key('background_tasks_stop_all')));
    await tester.pump();
    expect(cancelled, isEmpty);

    deviceCubit.setOnline(true);
    await tester.pumpAndSettle();
    final onlineStopAll = tester.widget<TextButton>(
      find.byKey(const Key('background_tasks_stop_all')),
    );
    expect(onlineStopAll.onPressed, isNotNull);
    final online = tester.widget<IconButton>(
      find.byKey(const Key('background_task_stop_task-a')),
    );
    expect(online.tooltip, 'Stop this task');
    await tester.tap(find.byKey(const Key('background_task_stop_task-a')));
    await tester.pump();
    expect(cancelled, ['call-a']);
  });

  testWidgets('the stop follows the conversation device through its cloud alias', (tester) async {
    final source = _NoFilesSource();
    final device = DeviceConfig(
      id: 'hw-1',
      hardwareId: 'hw-1',
      name: 'Mac',
      metadata: const {'cloud_device_id': 'cloud-1'},
      isOnline: true,
    );
    final deviceCubit = _StubDeviceCubit(device);
    final sessionCubit = _StubSessionCubit(
      Session(
        id: 'session-1',
        title: 'Session',
        deviceId: 'cloud-1',
        createdAt: DateTime.utc(2026, 1, 1),
        updatedAt: DateTime.utc(2026, 1, 1),
      ),
    );
    final messagesCubit = _StubMessagesCubit([
      movedCall(taskId: 'task-a', toolCallId: 'call-a'),
    ]);
    addTearDown(() async {
      await deviceCubit.close();
      await sessionCubit.close();
      await messagesCubit.close();
    });
    final controller = RightPanelController();
    addTearDown(controller.dispose);
    final composition = composeRightPanelTabRegistry(
      controller: controller,
      filesTreeController: FilesTreeController(source: source),
      fileViewerStore: FileViewerStore(source: source),
      onCancelBackgroundTask: (id) async {
        cancelled.add(id);
        return true;
      },
      onSkipWaitingRequest: (_) async => true,
    );

    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: MultiBlocProvider(
          providers: [
            BlocProvider<SessionCubit>.value(value: sessionCubit),
            BlocProvider<DeviceCubit>.value(value: deviceCubit),
            BlocProvider<SessionMessagesCubit>.value(value: messagesCubit),
          ],
          child: Scaffold(
            body: Builder(
              builder: (context) => composition.build(
                context,
                const RightPanelTab.backgroundTasks(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final stop = tester.widget<IconButton>(
      find.byKey(const Key('background_task_stop_task-a')),
    );
    expect(stop.onPressed, isNotNull, reason: 'the merged row represents the cloud id');
    expect(stop.tooltip, 'Stop this task');
    await tester.tap(find.byKey(const Key('background_task_stop_task-a')));
    await tester.pump();
    expect(cancelled, ['call-a']);
  });

  testWidgets('tapping a task shows its tool, times, status and the result when finished', (tester) async {
    final movedAt = DateTime.utc(2026, 1, 1, 12, 1);
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a', at: movedAt)],
    );

    expect(find.byKey(const Key('background_task_details_task-a')), findsNothing);

    await tester.tap(find.byKey(const Key('background_task_title_task-a')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_task_details_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_tool_task-a')), findsOneWidget);
    expect(find.text('shell_execute'), findsWidgets);
    expect(find.byKey(const Key('background_task_moved_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_status_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_finished_task-a')), findsNothing);
    expect(find.byKey(const Key('background_task_result_task-a')), findsNothing);

    await tester.tap(find.byKey(const Key('background_task_title_task-a')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_task_details_task-a')), findsNothing);
  });

  testWidgets('the list updates live and a finished task leaves it', (tester) async {
    final events = [movedCall(taskId: 'task-a', toolCallId: 'call-a')];
    await pumpSheet(tester, events: events);

    expect(find.byKey(const Key('background_task_task-b')), findsNothing);

    final more = [
      ...events,
      movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
    ];
    await pumpSheet(tester, events: more);
    expect(find.byKey(const Key('background_task_task-b')), findsOneWidget);

    final finished = [
      ...more,
      resultEntry(taskId: 'task-a', status: 'cancelled'),
    ];
    await pumpSheet(tester, events: finished);
    expect(
      find.byKey(const Key('background_task_task-a')),
      findsNothing,
      reason: 'a finished task stays in the conversation, not in this list',
    );
    expect(find.byKey(const Key('background_task_task-b')), findsOneWidget);
  });

  testWidgets('a moved call with a waiting card leaves the running section', (tester) async {
    final moved = movedCall(taskId: 'task-a', toolCallId: 'call-a');

    // Live: the durable block still says running, but the Client holds the
    // pending card for that call, so the call is listed as waiting instead.
    await pumpSheet(
      tester,
      events: [moved],
      pending: [pendingAskUser('call-a')],
    );
    expect(find.byKey(const Key('waiting_request_req-1')), findsOneWidget);
    expect(find.byKey(const Key('background_task_task-a')), findsNothing);

    // No card: the call is running again.
    await pumpSheet(tester, events: [moved]);
    expect(find.byKey(const Key('waiting_request_req-1')), findsNothing);
    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
  });

  testWidgets('the row of a waiting request opens its card and closes the sheet first', (tester) async {
    await pumpSheet(tester, pending: [waitingRequest('req-wait')]);

    await tester.tap(find.byKey(const Key('waiting_request_req-wait')));
    await tester.pump();

    expect(openedCards, ['session-1:req-wait']);
    expect(order, ['dismiss', 'open:req-wait'], reason: 'the sheet closes before the card is revealed');
  });

  testWidgets('a sibling draft survives another waiting card being removed', (tester) async {
    await pumpSheet(
      tester,
      size: const Size(800, 1200),
      pending: [
        waitingRequest('req-first'),
        waitingRequest('req-keep'),
      ],
    );
    await tester.tap(find.byKey(const ValueKey('permission_option_deny')).at(1));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('permission_deny_comment_input')), 'keep this comment');
    await tester.pump();
    expect(find.text('keep this comment'), findsOneWidget);

    // Removing the first card must not hand its element state to the second.
    await pumpSheet(
      tester,
      size: const Size(800, 1200),
      pending: [waitingRequest('req-keep')],
    );
    expect(find.byKey(const Key('waiting_request_card_req-keep')), findsOneWidget);
    expect(find.text('keep this comment'), findsOneWidget);
  });

  testWidgets('a waiting request renders its answerable card inline in the sheet', (tester) async {
    await pumpSheet(
      tester,
      pending: [waitingRequest('req-wait')],
    );

    expect(find.byKey(const Key('waiting_request_req-wait')), findsOneWidget);
    expect(find.byKey(const Key('permission_option_once')), findsOneWidget);
    expect(find.byKey(const Key('permission_option_always')), findsOneWidget);

    await tester.tap(find.byKey(const Key('permission_option_once')));
    await tester.pump();

    expect(inputCubit.approved, ['req-wait:once']);
  });

  testWidgets('each waiting kind answers from its inline card in the list', (tester) async {
    await pumpSheet(
      tester,
      size: const Size(800, 1800),
      pending: [
        waitingRequest('req-perm'),
        waitingRequest('req-question', tool: 'system_ask_user'),
        waitingRequest('req-secret', tool: DeviceSuspendedRequest.secretRequestToolName),
      ],
    );

    await tester.tap(find.byKey(const Key('permission_option_once')));
    await tester.pump();
    expect(inputCubit.approved, ['req-perm:once']);

    await tester.tap(find.byKey(const Key('predefined_option_1')));
    await tester.pump();
    expect(inputCubit.answers, hasLength(1));
    expect(inputCubit.answers.single['requestId'], 'req-question');
    final decoded = jsonDecode(inputCubit.answers.single['answer']!) as List<dynamic>;
    expect((decoded.single as Map<String, dynamic>)['answer'], 'Fast');

    await tester.enterText(find.byKey(const Key('secret_input_TOKEN')), 'sk-test');
    await tester.tap(find.byKey(const Key('secret_request_save_btn')));
    await tester.pump();
    expect(inputCubit.secrets.single['requestId'], 'req-secret');
    expect(inputCubit.secrets.single['values'], {'TOKEN': 'sk-test'});
  });

  testWidgets('the waiting section comes first with every waiting kind', (tester) async {
    await pumpSheet(
      tester,
      size: const Size(900, 2000),
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
      pending: [
        waitingRequest('req-permission'),
        waitingRequest('req-question', tool: 'system_ask_user'),
        waitingRequest('req-secret', tool: DeviceSuspendedRequest.secretRequestToolName),
      ],
    );

    expect(find.byKey(const Key('background_tasks_waiting_section')), findsOneWidget);
    expect(find.byKey(const Key('background_tasks_running_section')), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(const Key('background_tasks_waiting_section'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('background_tasks_running_section'))).dy),
    );
    for (final id in ['req-permission', 'req-question', 'req-secret']) {
      expect(find.byKey(Key('waiting_request_$id')), findsOneWidget, reason: id);
    }
    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
  });

  testWidgets('Skip all with one request sends it without a confirmation', (tester) async {
    await pumpSheet(tester, pending: [waitingRequest('req-1')]);

    await tester.tap(find.byKey(const Key('background_tasks_skip_all')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_tasks_skip_all_dialog')), findsNothing);
    expect(skipped, ['req-1']);
  });

  testWidgets('Skip all above one asks first and then skips every request', (tester) async {
    await pumpSheet(
      tester,
      pending: [waitingRequest('req-1'), waitingRequest('req-2')],
    );

    await tester.tap(find.byKey(const Key('background_tasks_skip_all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_tasks_skip_all_dialog')), findsOneWidget);
    expect(skipped, isEmpty);

    await tester.tap(find.byKey(const Key('background_tasks_skip_all_confirm')));
    await tester.pumpAndSettle();

    expect(skipped, ['req-1', 'req-2']);
  });

  testWidgets('Skip all can be cancelled from its confirmation', (tester) async {
    await pumpSheet(
      tester,
      pending: [waitingRequest('req-1'), waitingRequest('req-2')],
    );

    await tester.tap(find.byKey(const Key('background_tasks_skip_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(skipped, isEmpty);
  });

  testWidgets('Stop all with one task stops it without a confirmation', (tester) async {
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
    );

    await tester.tap(find.byKey(const Key('background_tasks_stop_all')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_tasks_stop_all_dialog')), findsNothing);
    expect(cancelled, ['call-a']);
  });

  testWidgets('Stop all above one asks first and then stops every live call', (tester) async {
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a'),
        movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
      ],
    );

    await tester.tap(find.byKey(const Key('background_tasks_stop_all')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_tasks_stop_all_dialog')), findsOneWidget);
    expect(cancelled, isEmpty);

    await tester.tap(find.byKey(const Key('background_tasks_stop_all_confirm')));
    await tester.pumpAndSettle();

    expect(cancelled, ['call-a', 'call-b']);
  });

  testWidgets('a skip that was not sent says so instead of claiming success', (tester) async {
    skipSucceeds = false;
    await pumpSheet(tester, pending: [waitingRequest('req-1')]);

    await tester.tap(find.byKey(const Key('background_tasks_skip_all')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_tasks_action_not_sent')), findsOneWidget);
  });

  testWidgets('a stop that was not sent says so and keeps the task', (tester) async {
    cancelSucceeds = false;
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
    );

    await tester.tap(find.byKey(const Key('background_task_stop_task-a')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_tasks_action_not_sent')), findsOneWidget);
    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
  });

  testWidgets('Stop all confirms by task count even when one task has no tool call id', (tester) async {
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a'),
        movedCall(taskId: 'task-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
      ],
    );

    await tester.tap(find.byKey(const Key('background_tasks_stop_all')));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('background_tasks_stop_all_dialog')),
      findsOneWidget,
      reason: 'two tasks are about to be affected, even if one cannot be stopped',
    );

    await tester.tap(find.byKey(const Key('background_tasks_stop_all_confirm')));
    await tester.pumpAndSettle();

    expect(cancelled, ['call-a']);
  });

  testWidgets('a row with no waiting card still expands its details', (tester) async {
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
    );

    await tester.tap(find.byKey(const Key('background_task_title_task-a')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_task_details_task-a')), findsOneWidget);
  });

  testWidgets('360-wide Arabic RTL sheet keeps touch targets and never overflows', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    const liveId = 'task-live-0123456789abcdefghijklmnop';
    const secondId = 'task-two-0123456789abcdefghijklmnop';
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: liveId, toolCallId: 'call-live'),
        movedCall(taskId: secondId, toolCallId: 'call-two', at: DateTime.utc(2026, 1, 1, 12, 1)),
      ],
      pending: [waitingRequest('req-ar')],
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
      size: const Size(360, 800),
    );

    final stopSize = tester.getSize(find.byKey(const Key('background_task_stop_$liveId')));
    expect(stopSize.width, ToolRowActionButton.phoneActionWidth);
    expect(
      stopSize.height,
      tester
          .getSize(
            find.ancestor(
              of: find.byKey(const Key('background_task_stop_$liveId')),
              matching: find.byType(ToolRowLayout),
            ),
          )
          .height,
      reason: 'the stop stays inside its row in the sheet',
    );
    expect(find.text('بانتظارك'), findsWidgets);
    expect(find.byKey(const Key('waiting_request_req-ar')), findsOneWidget);
    expect(find.byKey(const Key('background_tasks_skip_all')), findsOneWidget);

    await tester.tap(find.byKey(const Key('background_task_title_$secondId')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_task_details_$secondId')), findsOneWidget);
    expect(find.text('قيد التشغيل'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    testWidgets('the running section title is fully visible in ${locale.languageCode}', (tester) async {
      await pumpSheet(
        tester,
        events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
        locale: locale,
        direction: locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr,
        size: const Size(360, 800),
      );
      final l10n = lookupAppLocalizations(locale);
      final title = find.text(l10n.backgroundTasksRunningTitle(1));
      expect(title, findsOneWidget);
      final widget = tester.widget<Text>(title);
      expect(widget.overflow, isNot(TextOverflow.ellipsis));
      expect(widget.maxLines, isNull);
      final titleRect = tester.getRect(title);
      // The widget test font is wider than the app font; a wrapped title is
      // still complete as long as it is never ellipsized and never overlaps.
      expect(titleRect.height, lessThanOrEqualTo(32), reason: 'title stays within two lines');
      final stopAllRect = tester.getRect(find.byKey(const Key('background_tasks_stop_all')));
      expect(titleRect.overlaps(stopAllRect), isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('the empty state is one message', (tester) async {
    await pumpSheet(tester, events: const []);
    expect(find.byKey(const Key('background_tasks_empty')), findsOneWidget);
    expect(find.text('No background tasks in this conversation.'), findsOneWidget);
  });

  testWidgets('the empty message returns once the last task ends', (tester) async {
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
    );
    expect(find.byKey(const Key('background_tasks_empty')), findsNothing);

    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a'),
        resultEntry(taskId: 'task-a', status: 'done'),
      ],
    );

    expect(
      find.byKey(const Key('background_tasks_empty')),
      findsOneWidget,
      reason: 'the finished task leaves the list, so the tab says it is empty instead of going blank',
    );
  });

  testWidgets('340-wide Arabic RTL sheet preserves the running word and truncates only the command', (tester) async {
    await tester.runAsync(() async {
      final loader = FontLoader('Cairo');
      for (final weight in ['Regular', 'Medium', 'SemiBold']) {
        loader.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
      }
      await loader.load();
    });
    final command = 'sleep 10 && ${List.filled(20, 'echo output').join(' && ')}';
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a', command: command)],
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
      size: const Size(340, 800),
      theme: ThemeData(fontFamily: 'Cairo'),
    );

    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byKey(const Key('right_panel_sheet')))),
      TextDirection.rtl,
    );
    expect(find.text('المهام في الخلفية'), findsOneWidget);
    expect(find.byKey(const Key('background_task_id_task-a')), findsNothing);
    final title = find.byKey(const Key('background_task_title_task-a'));
    final prefix = '${lookupAppLocalizations(const Locale('ar')).statusRunning}: ';
    final paragraphs = tester.renderObjectList<RenderParagraph>(
      find.descendant(of: title, matching: find.byType(RichText)),
    ).toList();
    final word = paragraphs.singleWhere((paragraph) => paragraph.text.toPlainText() == prefix);
    final detail = paragraphs.singleWhere((paragraph) => paragraph.text.toPlainText() == command);
    expect(word.size.width, closeTo(word.getMaxIntrinsicWidth(double.infinity), 0.01));
    expect(word.didExceedMaxLines, isFalse);
    expect(detail.didExceedMaxLines, isTrue);
    expect(detail.textDirection, TextDirection.ltr);
    expect(find.bySemanticsLabel(RegExp(RegExp.escape('$prefix$command'))), findsOneWidget);

    await tester.tap(find.byKey(const Key('background_task_title_task-a')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_task_details_task-a')), findsOneWidget);
  });

  // ─── Agent task source (Task 929) ────────────────────────────────────────────

  testWidgets('Agent list: running row reads the description, opened it shows live output and polls until closed or ended', (tester) async {
    final reads = <String>[];
    var output = '';
    Future<AgentBackgroundTaskOutput?> read(String taskId) async {
      reads.add(taskId);
      return AgentBackgroundTaskOutput(
        taskId: taskId,
        state: BackgroundTaskState.running,
        output: output,
        truncated: false,
      );
    }

    await pumpAgentTab(
      tester,
      view: agentView(live: [agentTask('task-live', description: 'Watch for new events', command: 'node supervisor.mjs watch --once')]),
      onReadOutput: read,
    );

    expect(_titleText(tester, 'task-live'), contains('Running: Watch for new events'));
    expect(find.byKey(const Key('background_task_duration_task-live')), findsOneWidget);
    expect(find.byKey(const Key('background_task_stop_task-live')), findsOneWidget);

    await tester.tap(find.byKey(const Key('background_task_task-live')));
    await tester.pump();
    expect(reads, ['task-live']);
    expect(find.byKey(const Key('background_task_output_task-live')), findsOneWidget);
    expect(find.text('No output yet'), findsOneWidget);
    expect(find.textContaining('node supervisor.mjs watch --once'), findsOneWidget);

    output = 'listening on :3000';
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
    expect(reads.length, 2, reason: 'the opened running task polls about every two seconds');
    expect(find.textContaining('listening on :3000'), findsOneWidget);

    // Closing the row stops the poll and keeps the read at two.
    await tester.tap(find.byKey(const Key('background_task_task-live')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(reads.length, 2, reason: 'a closed task stops polling');

    // Reopened, then the task ends: one last read and no more polling.
    await tester.tap(find.byKey(const Key('background_task_task-live')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    expect(reads.length, 4);
    await pumpAgentTab(
      tester,
      view: agentView(
        live: const [],
        finished: [agentTask('task-live', description: 'Watch for new events', command: 'node supervisor.mjs watch --once', state: BackgroundTaskState.done)],
      ),
      onReadOutput: read,
    );
    await tester.pump();
    expect(reads.length, 5, reason: 'one last read when the running task ends');
    await tester.pump(const Duration(seconds: 6));
    expect(reads.length, 5, reason: 'an ended task stops polling');
  });

  testWidgets('Agent list: Finished shows newest first, Load more only with more, opening reads the result once', (tester) async {
    final reads = <String>[];
    var loadMoreCalls = 0;
    Future<AgentBackgroundTaskOutput?> read(String taskId) async {
      reads.add(taskId);
      return AgentBackgroundTaskOutput(
        taskId: taskId,
        state: BackgroundTaskState.done,
        output: 'All tests passed!',
        truncated: false,
      );
    }

    await pumpAgentTab(
      tester,
      view: agentView(
        finished: [
          agentTask('task-new', description: 'Run the client tests', command: 'sanad-dev test', state: BackgroundTaskState.done, runtimeMs: 724000),
          agentTask('task-old', description: 'Follow the server log', command: 'tail -f log', state: BackgroundTaskState.cancelled, runtimeMs: 190000),
        ],
        hasMore: true,
      ),
      onReadOutput: read,
      onLoadMore: () async => loadMoreCalls++,
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_tasks_finished_section')), findsOneWidget);
    expect(_titleText(tester, 'task-new'), contains('Ran: Run the client tests'));
    expect(_titleText(tester, 'task-old'), contains('Cancelled: Follow the server log'));
    expect(
      tester.getTopLeft(find.byKey(const Key('background_task_task-new'))).dy,
      lessThan(tester.getTopLeft(find.byKey(const Key('background_task_task-old'))).dy),
      reason: 'newest finish first',
    );
    expect(find.text('12m 4s'), findsOneWidget);

    await tester.tap(find.byKey(const Key('background_tasks_load_more')));
    await tester.pump();
    expect(loadMoreCalls, 1);

    await tester.tap(find.byKey(const Key('background_task_task-new')));
    await tester.pump();
    await tester.pump();
    expect(reads, ['task-new']);
    expect(find.textContaining('All tests passed!'), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(reads, ['task-new'], reason: 'a finished task never polls');
  });

  testWidgets('Agent list: an opened finished task shows only the output phrase for done, failed and cancelled results', (tester) async {
    final outputs = <String, String>{
      'task-done': jsonEncode({
        'output': 'Command executed successfully (no output).',
        'duration_ms': 23541,
        'exit_code': 0,
      }),
      'task-failed': jsonEncode({
        'isError': true,
        'output': 'Command failed with exit code 2.',
        'duration_ms': 120,
        'exit_code': 2,
      }),
      'task-cancelled': jsonEncode({
        'isError': true,
        'output': 'Command cancelled by user.',
        'duration_ms': 38556,
        'cleanup_outcome': 'exited',
        'terminal_reason': 'cancelled_by_user',
      }),
    };
    Future<AgentBackgroundTaskOutput?> read(String taskId) async => AgentBackgroundTaskOutput(
      taskId: taskId,
      state: BackgroundTaskState.done,
      output: outputs[taskId]!,
      truncated: false,
    );

    await pumpAgentTab(
      tester,
      view: agentView(
        finished: [
          agentTask('task-done', state: BackgroundTaskState.done),
          agentTask('task-failed', state: BackgroundTaskState.error),
          agentTask('task-cancelled', state: BackgroundTaskState.cancelled),
        ],
      ),
      onReadOutput: read,
      size: const Size(800, 1600),
    );
    await tester.pumpAndSettle();

    Future<void> openAndExpect(String taskId, String expected) async {
      await tester.tap(find.byKey(Key('background_task_$taskId')));
      await tester.pump();
      await tester.pump();
      expect(find.text(expected), findsOneWidget, reason: '$taskId shows its output phrase');
      expect(find.textContaining('"duration_ms"'), findsNothing, reason: '$taskId hides the result envelope');
      expect(find.textContaining('"output"'), findsNothing, reason: '$taskId hides the result envelope');
    }

    await openAndExpect('task-done', 'Command executed successfully (no output).');
    await openAndExpect('task-failed', 'Command failed with exit code 2.');
    await openAndExpect('task-cancelled', 'Command cancelled by user.');
  });

  testWidgets('Agent list: failed, timed out and interrupted finished rows keep their state words', (tester) async {
    await pumpAgentTab(
      tester,
      view: agentView(
        finished: [
          agentTask('task-failed', state: BackgroundTaskState.error),
          agentTask('task-timeout', state: BackgroundTaskState.timedOut),
          agentTask('task-interrupted', state: BackgroundTaskState.interrupted),
        ],
      ),
      size: const Size(800, 1200),
    );
    expect(_titleText(tester, 'task-failed'), contains('Failed'));
    expect(_titleText(tester, 'task-timeout'), contains('Timed out'));
    expect(_titleText(tester, 'task-interrupted'), contains('Interrupted'));
    expect(find.byKey(const Key('background_tasks_load_more')), findsNothing, reason: 'no more pages, no button');
  });

  testWidgets('Agent list: 360-wide Arabic RTL shows the Arabic finished section, Load more and no-output text', (tester) async {
    await pumpAgentTab(
      tester,
      view: agentView(
        live: [agentTask('task-live', description: 'مراقبة الأحداث الجديدة', command: 'node watch.js')],
        finished: [agentTask('task-done', description: 'تشغيل الاختبارات', state: BackgroundTaskState.done)],
        hasMore: true,
      ),
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
      size: const Size(360, 800),
      onLoadMore: () async {},
      onReadOutput: (id) async => AgentBackgroundTaskOutput(
        taskId: id,
        state: BackgroundTaskState.running,
        output: '',
        truncated: false,
      ),
    );

    expect(find.text('منتهية'), findsOneWidget);
    expect(find.text('تحميل المزيد'), findsOneWidget);
    await tester.tap(find.byKey(const Key('background_task_task-live')));
    await tester.pump();
    expect(find.text('لا توجد مخرجات بعد'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('older Agent keeps today\'s rows: no Finished section and the metadata details', (tester) async {
    await pumpAgentTab(
      tester,
      view: BackgroundTasksView.fromState([movedCall(taskId: 'task-a', toolCallId: 'call-a')], pendingRequests: const [], sessionId: 'session-1'),
      size: const Size(800, 1200),
    );
    expect(find.byKey(const Key('background_tasks_finished_section')), findsNothing);
    expect(find.byKey(const Key('background_tasks_load_more')), findsNothing);
    await tester.tap(find.byKey(const Key('background_task_task-a')));
    await tester.pump();
    expect(find.byKey(const Key('background_task_details_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_output_task-a')), findsNothing);
  });

  testWidgets('opening the panel reads the Agent list once and counts the same Agent view', (tester) async {
    final agent = DeviceConfig(id: 'device-1', name: 'Mac', isOnline: true);
    final repository = _ListOnlyRepository()
      ..response = AgentBackgroundTaskList(
        live: [agentTask('task-old', description: 'Watch for new events')],
        finished: const [],
        hasMore: false,
        nextCursor: null,
      );
    final deviceCubit = _StubDeviceCubit(agent);
    final sessionCubit = _StubSessionCubit(
      Session(id: 'session-1', title: 'Conversation', deviceId: 'device-1', createdAt: DateTime.utc(2026), updatedAt: DateTime.utc(2026)),
    );
    final source = BackgroundTaskSourceCubit(
      agentStates: deviceCubit.stream,
      agentState: () => deviceCubit.state,
      sessionStates: sessionCubit.stream,
      sessionState: () => sessionCubit.state,
      repository: repository,
      supportsTaskSource: (_) => true,
    );
    final messagesCubit = _StubMessagesCubit(const [], sessionId: 'session-1');
    await tester.pumpWidget(
      BlocProvider<SessionMessagesCubit>.value(
        value: messagesCubit,
        child: MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: BackgroundTasksTabHost(source: source)),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    // One read on the conversation bind and one when the panel opened, none else.
    expect(repository.requests, ['session-1', 'session-1']);
    expect(find.byKey(const Key('background_task_task-old')), findsOneWidget);
    expect(find.text('1 running in the background'), findsOneWidget);
    await tester.pump(const Duration(seconds: 30));
    expect(repository.requests.length, 2, reason: 'the list is never polled');
    unawaited(source.close());
  });
}

String _titleText(WidgetTester tester, String taskId) {
  final title = find.byKey(Key('background_task_title_$taskId'));
  final parts = find.descendant(of: title, matching: find.byType(RichText));
  if (parts.evaluate().isEmpty) {
    return tester.widget<RichText>(title).text.toPlainText();
  }
  return tester.widgetList<RichText>(parts).map((rich) => rich.text.toPlainText()).join();
}

AgentBackgroundTask agentTask(
  String id, {
  String description = 'Watch for new events',
  String command = 'node watch.js',
  BackgroundTaskState state = BackgroundTaskState.running,
  int? runtimeMs,
}) => AgentBackgroundTask(
  taskId: id,
  toolCallId: 'call-$id',
  toolName: 'shell_execute',
  arguments: {'command': command, 'description': description},
  state: state,
  startedAt: DateTime.utc(2026, 12, 28, 9),
  movedAt: DateTime.utc(2026, 12, 28, 9),
  finishedAt: state == BackgroundTaskState.running ? null : DateTime.utc(2026, 12, 28, 9, 12),
  runtimeMs: runtimeMs,
);

BackgroundTasksView agentView({
  List<AgentBackgroundTask> live = const [],
  List<AgentBackgroundTask> finished = const [],
  bool hasMore = false,
}) => BackgroundTasksView.fromAgentTasks(
  live: live,
  finished: finished,
  hasMoreFinished: hasMore,
  sessionId: 'session-1',
);

Future<void> pumpAgentTab(
  WidgetTester tester, {
  required BackgroundTasksView view,
  Future<AgentBackgroundTaskOutput?> Function(String taskId)? onReadOutput,
  Future<void> Function()? onLoadMore,
  Locale locale = const Locale('en'),
  TextDirection direction = TextDirection.ltr,
  Size size = const Size(360, 800),
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Directionality(
        textDirection: direction,
        child: Scaffold(
          body: BackgroundTasksTab(
            view: view,
            onReadOutput: onReadOutput,
            onLoadMoreFinished: onLoadMore,
            onCancelTask: (id) async => true,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

/// A minimal repository for the host's open read: only the list answer.
class _ListOnlyRepository extends FakeConversationRepository {
  AgentBackgroundTaskList? response;
  final List<String> requests = [];

  @override
  Future<AgentBackgroundTaskList?> loadBackgroundTasks(
    DeviceConfig agent,
    String sessionId, {
    int limit = 10,
    String? cursor,
  }) async {
    requests.add(sessionId);
    return response;
  }
}

class _RecordingInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _RecordingInputCubit() : super(const ConversationInputState());

  final List<String> approved = [];
  final List<Map<String, String>> answers = [];
  final List<String?> deniedComments = [];
  final List<String> skips = [];
  final List<Map<String, Object>> secrets = [];

  @override
  Future<void> approvePendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String scope,
  }) async {
    approved.add('${request.requestId}:$scope');
  }

  @override
  Future<bool> denyPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    String? comment,
  }) async {
    deniedComments.add(comment);
    return true;
  }

  @override
  Future<void> answerPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String answer,
  }) async {
    answers.add({'requestId': request.requestId, 'answer': answer});
  }

  @override
  Future<bool> skipPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
  }) async {
    skips.add(request.requestId);
    return true;
  }

  @override
  Future<bool> submitSecretRequest({
    required DeviceSuspendedRequest request,
    required Map<String, String> values,
  }) async {
    secrets.add({'requestId': request.requestId, 'values': Map<String, String>.of(values)});
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubDeviceCubit extends Cubit<DeviceState> implements DeviceCubit {
  _StubDeviceCubit(DeviceConfig agent) : super(DeviceActive(activeAgent: agent, agents: [agent]));

  void setOnline(bool value) {
    final current = state;
    if (current is! DeviceActive) return;
    final updated = current.activeAgent.copyWith(isOnline: value);
    emit(DeviceActive(activeAgent: updated, agents: [updated]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubSessionCubit extends Cubit<SessionState> implements SessionCubit {
  _StubSessionCubit(Session session) : super(SessionState(selectedSession: session));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubMessagesCubit extends Cubit<SessionMessagesState> implements SessionMessagesCubit {
  _StubMessagesCubit(List<CanonicalEvent> messages, {String? sessionId})
    : super(SessionMessagesState(messages: messages, activeSessionId: sessionId));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoFilesSource implements WorkspaceFileSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
