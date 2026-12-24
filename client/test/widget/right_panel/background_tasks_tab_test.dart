import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/models/session.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_messages_state.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/session_state.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/right_panel/domain/right_panel_tab.dart';
import 'package:sanad_client/features/right_panel/domain/workspace_file_source.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_controller.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_registry.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_tab_registry_composition.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_projection.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/file_viewer_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/files_tab.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/right_panel_sheet.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

CanonicalEvent movedCall({
  required String taskId,
  required String toolCallId,
  String state = 'running',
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
      'input': {'command': 'sleep 10'},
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
DeviceSuspendedRequest pendingAskUser(String toolCallId) =>
    DeviceSuspendedRequest.fromJson({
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

void main() {
  late RightPanelController panel;
  late RightPanelTabRegistry registry;
  late List<String> cancelled;
  late List<String> openedCards;
  late List<String> order;
  var currentEvents = const <CanonicalEvent>[];
  var currentPending = const <DeviceSuspendedRequest>[];

  setUp(() {
    panel = RightPanelController();
    cancelled = <String>[];
    openedCards = <String>[];
    order = <String>[];
    registry = RightPanelTabRegistry()
      ..register(
        RightPanelTabKind.backgroundTasks,
        builder: (context, tab) => BackgroundTasksTab(
          view: BackgroundTasksView.fromState(
            currentEvents,
            pendingRequests: currentPending,
          ),
          onCancelTask: cancelled.add,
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

  tearDown(() => panel.dispose());

  Future<void> pumpSheet(
    WidgetTester tester, {
    required List<CanonicalEvent> events,
    List<DeviceSuspendedRequest> pending = const [],
    Locale locale = const Locale('en'),
    TextDirection direction = TextDirection.ltr,
    Size size = const Size(360, 800),
  }) async {
    currentEvents = events;
    currentPending = pending;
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
            body: RightPanelSheet(controller: panel, registry: registry),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists each task once with its state and stops exactly one', (tester) async {
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a', at: DateTime.utc(2026, 1, 1, 12, 1)),
        movedCall(taskId: 'task-b', toolCallId: 'call-b', at: DateTime.utc(2026, 1, 1, 12, 2)),
        resultEntry(taskId: 'task-b', status: 'done'),
      ],
    );

    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_task-b')), findsOneWidget);
    expect(find.byKey(const Key('background_task_state_task-a')), findsOneWidget);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('Finished'), findsOneWidget);

    // Only the live task offers a stop, and it is a stop glyph, not an x.
    expect(find.byKey(const Key('background_task_stop_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_stop_task-b')), findsNothing);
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
      onCancelBackgroundTask: cancelled.add,
      onOpenPendingCard: (_, _) {},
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

    deviceCubit.setOnline(true);
    await tester.pumpAndSettle();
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
      onCancelBackgroundTask: cancelled.add,
      onOpenPendingCard: (_, _) {},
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
    final finishedAt = DateTime.utc(2026, 1, 1, 12, 5);
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a', at: movedAt),
        resultEntry(taskId: 'task-a', status: 'done', at: finishedAt),
      ],
    );

    expect(find.byKey(const Key('background_task_details_task-a')), findsNothing);

    await tester.tap(find.byKey(const Key('background_task_task-a')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('background_task_details_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_tool_task-a')), findsOneWidget);
    expect(find.text('shell_execute'), findsWidgets);
    expect(find.byKey(const Key('background_task_moved_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_finished_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_status_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_result_task-a')), findsOneWidget);
    expect(find.textContaining('hello world'), findsOneWidget);

    await tester.tap(find.byKey(const Key('background_task_task-a')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_task_details_task-a')), findsNothing);
  });

  testWidgets('the list updates live and a finished task stays', (tester) async {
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
    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
    expect(find.byKey(const Key('background_task_stop_task-a')), findsNothing);
    expect(find.text('Cancelled'), findsOneWidget);
  });

  testWidgets('a task waiting for the user says Waiting for you, live and after reload', (tester) async {
    final moved = movedCall(taskId: 'task-a', toolCallId: 'call-a');

    // Live: the durable block still says running, but the Client holds the
    // pending card for that call, so the task is waiting.
    await pumpSheet(
      tester,
      events: [moved],
      pending: [pendingAskUser('call-a')],
    );
    expect(find.text('Waiting for you'), findsOneWidget);
    expect(find.text('Running'), findsNothing);

    // Reload: the durable row is the source, and no pending card survives.
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a', state: 'awaiting_user')],
    );
    expect(find.text('Waiting for you'), findsOneWidget);
    expect(find.text('Running'), findsNothing);

    // A call with no pending card and no awaiting row is running again.
    await pumpSheet(tester, events: [moved]);
    expect(find.text('Running'), findsOneWidget);
    expect(find.text('Waiting for you'), findsNothing);
  });

  testWidgets('the row of a waiting task opens its card and closes the sheet first', (tester) async {
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a')],
      pending: [pendingAskUser('call-a')],
    );

    await tester.tap(find.byKey(const Key('background_task_task-a')));
    await tester.pump();

    expect(openedCards, ['session-1:req-1']);
    expect(order, ['dismiss', 'open:req-1'], reason: 'the sheet closes before the card is revealed');
  });

  testWidgets('a row with no waiting card still expands its details', (tester) async {
    await pumpSheet(
      tester,
      events: [movedCall(taskId: 'task-a', toolCallId: 'call-a', state: 'awaiting_user')],
    );

    await tester.tap(find.byKey(const Key('background_task_task-a')));
    await tester.pumpAndSettle();

    expect(openedCards, isEmpty);
    expect(find.byKey(const Key('background_task_details_task-a')), findsOneWidget);
  });

  testWidgets('360-wide Arabic RTL sheet keeps touch targets and never overflows', (tester) async {
    const liveId = 'task-live-0123456789abcdefghijklmnop';
    const doneId = 'task-done-0123456789abcdefghijklmnop';
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: liveId, toolCallId: 'call-live'),
        movedCall(taskId: doneId, toolCallId: 'call-done', at: DateTime.utc(2026, 1, 1, 12, 1)),
        resultEntry(
          taskId: doneId,
          status: 'timedOut',
          text: 'Background task $doneId timed out.\nOutput:\n${'line of output\n' * 30}',
        ),
      ],
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
      size: const Size(360, 800),
    );

    expect(
      tester.getSize(find.byKey(const Key('background_task_stop_$liveId'))),
      const Size(48, 48),
      reason: 'the stop stays a touch target in the sheet',
    );
    expect(find.byKey(const Key('background_task_stop_$doneId')), findsNothing);
    expect(find.text('انتهت مهلتها'), findsOneWidget);

    await tester.tap(find.byKey(const Key('background_task_$doneId')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('background_task_details_$doneId')), findsOneWidget);
    expect(find.byKey(const Key('background_task_result_$doneId')), findsOneWidget);
  });

  testWidgets('the empty state is one message', (tester) async {
    await pumpSheet(tester, events: const []);
    expect(find.byKey(const Key('background_tasks_empty')), findsOneWidget);
    expect(find.text('No background tasks in this conversation.'), findsOneWidget);
  });

  testWidgets('360-wide Arabic RTL sheet is mirrored with the task id and result LTR', (tester) async {
    await pumpSheet(
      tester,
      events: [
        movedCall(taskId: 'task-a', toolCallId: 'call-a'),
        resultEntry(taskId: 'task-a', status: 'done'),
      ],
      locale: const Locale('ar'),
      direction: TextDirection.rtl,
      size: const Size(360, 800),
    );

    expect(find.byKey(const Key('background_task_task-a')), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byKey(const Key('right_panel_sheet')))),
      TextDirection.rtl,
    );
    expect(find.text('المهام في الخلفية'), findsOneWidget);
    expect(find.text('انتهت'), findsOneWidget);

    final idText = find.byKey(const Key('background_task_id_task-a'));
    expect(idText, findsOneWidget);
    expect(
      Directionality.of(tester.element(idText)),
      TextDirection.ltr,
      reason: 'a task id is Latin technical text and stays LTR in an RTL sheet',
    );

    await tester.tap(find.byKey(const Key('background_task_task-a')));
    await tester.pumpAndSettle();
    final result = find.byKey(const Key('background_task_result_task-a'));
    expect(result, findsOneWidget);
    expect(Directionality.of(tester.element(result)), TextDirection.ltr);
  });
}

class _StubDeviceCubit extends Cubit<DeviceState> implements DeviceCubit {
  _StubDeviceCubit(DeviceConfig agent)
    : super(DeviceActive(activeAgent: agent, agents: [agent]));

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
  _StubSessionCubit(Session session)
    : super(SessionState(selectedSession: session));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _StubMessagesCubit extends Cubit<SessionMessagesState>
    implements SessionMessagesCubit {
  _StubMessagesCubit(List<CanonicalEvent> messages)
    : super(SessionMessagesState(messages: messages));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _NoFilesSource implements WorkspaceFileSource {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
