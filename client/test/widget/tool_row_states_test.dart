import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/devices/domain/models/capability.dart';
import 'package:sanad_client/features/devices/domain/models/device_config.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_capabilities_state.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_cubit.dart';
import 'package:sanad_client/features/devices/presentation/bloc/device_state.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/app_markdown_renderer.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/file_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/web_tool_tile.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';

class _HostDeviceCubit extends Cubit<DeviceState> implements DeviceCubit {
  _HostDeviceCubit(DeviceConfig device) : super(DeviceActive(activeAgent: device, agents: [device]));

  void setOnline(bool value) {
    final current = state;
    if (current is! DeviceActive) return;
    final updated = current.activeAgent.copyWith(isOnline: value);
    emit(DeviceActive(activeAgent: updated, agents: [updated]));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HostCapabilitiesCubit extends Cubit<DeviceCapabilitiesState> implements DeviceCapabilitiesCubit {
  _HostCapabilitiesCubit()
    : super(
        const DeviceCapabilitiesState(
          capabilitiesByAgentId: {
            'agent-1': Capability(backgroundCapableTools: {'shell_execute'}),
          },
        ),
      );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HostInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _HostInputCubit() : super(const ConversationInputState());

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

CanonicalEvent _toolEvent({
  String id = 'tool-1',
  String toolName = 'shell_execute',
  EventStatus status = EventStatus.done,
  String? toolCallId = 'call-1',
  int? runtimeMs,
  Map<String, dynamic>? metadata,
  String command = 'sleep 10',
}) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: status,
  text: '',
  timestamp: DateTime.utc(2026, 1, 1, 12),
  runtimeMs: runtimeMs,
  toolCallId: toolCallId,
  tool: {
    'name': toolName,
    'input': {'command': command},
    'output': status == EventStatus.running ? null : 'done',
  },
  metadata: metadata,
);

CanonicalEvent _backgroundEvent({String state = 'running'}) => _toolEvent(
  id: 'tool-bg',
  toolCallId: 'call-1',
  metadata: {
    'background': {
      'state': state,
      'task_id': 'task-12345678-abcd',
      'moved_at': '2026-01-01T12:00:30.000Z',
    },
  },
);

Widget _host(
  Widget child, {
  Set<String> tools = const {'shell_execute'},
  VoidCallback? openBackgroundTasks,
  void Function(String)? onSend,
  void Function(String)? onCancel,
  bool online = true,
  double textScale = 1.0,
  ValueNotifier<DateTime>? clock,
  Locale locale = const Locale('en'),
  TextDirection? direction,
  String? fontFamily,
}) {
  Widget body = RightPanelOpenIntent(
    openFile: (_) {},
    openBackgroundTasks: openBackgroundTasks,
    child: BackgroundToolControlsScope(
      backgroundCapableTools: tools,
      onSendToBackground: (id) async => onSend?.call(id),
      onCancelToolCall: (id) async => onCancel?.call(id),
      online: online,
      child: child,
    ),
  );
  if (clock != null) body = ConversationClockScope(clock: clock, child: body);
  if (direction != null) body = Directionality(textDirection: direction, child: body);
  return MaterialApp(
    theme: fontFamily == null ? null : ThemeData(fontFamily: fontFamily),
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Scaffold(body: body),
  );
}

void main() {
  testWidgets('the conversation chevron stays synchronized when expansion reverses', (tester) async {
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: EventTile(event: _toolEvent()))));
    final chevron = find.byIcon(Icons.chevron_right);
    await tester.tap(chevron);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(chevron);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));

    final rotation = tester.widget<RotationTransition>(
      find.ancestor(of: chevron, matching: find.byType(RotationTransition)),
    );
    final body = tester.widget<SizeTransition>(
      find.descendant(of: find.byType(EventTile), matching: find.byType(SizeTransition)).first,
    );
    expect(body.sizeFactor.value, greaterThan(0));
    expect(rotation.turns.value, closeTo(body.sizeFactor.value / 4, 0.001));
  });

  // Real glyph widths: the default test font is a fixed square, so a tick that
  // gains a digit could never show the shift this suite pins.
  setUpAll(() async {
    final loader = FontLoader('Cairo');
    for (final weight in ['Regular', 'Medium', 'SemiBold', 'Bold']) {
      loader.addFont(rootBundle.load('assets/fonts/Cairo-$weight.ttf'));
    }
    await loader.load();
  });

  testWidgets('a ticking duration keeps one width per unit so a tick moves nothing', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final start = DateTime.utc(2026, 1, 1, 12);
    final clock = ValueNotifier<DateTime>(start);
    addTearDown(clock.dispose);
    const longCommand =
        'echo a-very-long-command-argument-that-must-ellipsize-so-the-title-takes-every-available-pixel';
    final event = _toolEvent(
      status: EventStatus.running,
      command: longCommand,
      metadata: const {'started_at': '2026-01-01T12:00:00.000Z'},
    );

    final timer = find.byKey(const Key('tool_header_timer'));
    final chevron = find.byIcon(Icons.chevron_right);
    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    Rect title() => tester.getRect(
      find.descendant(of: find.byType(ToolRowLayout), matching: find.byType(Flexible)).first,
    );

    for (final locale in const [Locale('en'), Locale('ar')]) {
      final direction = locale.languageCode == 'ar' ? TextDirection.rtl : TextDirection.ltr;
      for (final (before, after, beforeText, afterText) in const [
        (Duration(seconds: 9), Duration(seconds: 10), '9s', '10s'),
        (Duration(minutes: 1, seconds: 9), Duration(minutes: 1, seconds: 10), '1m 9s', '1m 10s'),
      ]) {
        final reason = '$beforeText to $afterText ${locale.languageCode}';
        clock.value = start.add(before);
        await tester.pumpWidget(
          _host(
            EventTile(event: event),
            clock: clock,
            locale: locale,
            direction: direction,
            fontFamily: 'Cairo',
          ),
        );
        await tester.pump();
        expect(find.text(beforeText), findsOneWidget, reason: reason);
        final titleBefore = title();
        final chevronBefore = tester.getRect(chevron);
        final sendBefore = tester.getRect(send);
        final timerBefore = tester.getRect(timer);

        clock.value = start.add(after);
        await tester.pump();
        expect(find.text(afterText), findsOneWidget, reason: reason);

        expect(title(), titleBefore, reason: 'the ellipsis stays: $reason');
        expect(tester.getRect(chevron), chevronBefore, reason: 'the chevron stays: $reason');
        expect(tester.getRect(send), sendBefore, reason: 'the controls stay: $reason');
        expect(tester.getRect(timer), timerBefore, reason: 'the duration box stays: $reason');
      }
    }
  });

  testWidgets('a settled sub-second duration reserves nothing extra', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    await tester.pumpWidget(
      _host(EventTile(event: _toolEvent(runtimeMs: 200)), fontFamily: 'Cairo'),
    );

    final timer = find.byKey(const Key('tool_header_runtime'));
    final text = tester.widget<Text>(timer);
    final effectiveStyle = DefaultTextStyle.of(tester.element(timer)).style.merge(text.style);
    final painter = TextPainter(
      text: TextSpan(text: '0.2s', style: effectiveStyle),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(tester.element(timer)),
    )..layout();
    addTearDown(painter.dispose);
    expect(tester.getSize(timer).width, closeTo(painter.width, 0.01));
  });

  testWidgets('mobile foreground running row has only the layers send control with a wide target', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final sent = <String>[];
    await tester.pumpWidget(
      _host(
        EventTile(event: _toolEvent(status: EventStatus.running)),
        onSend: sent.add,
      ),
    );

    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    expect(send, findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_background_mark_task-12345678-abcd')), findsNothing);
    expect(find.text('Send to background'), findsNothing);
    expect(find.byTooltip('Send to background'), findsOneWidget);
    final sendSize = tester.getSize(send);
    expect(sendSize.width, greaterThanOrEqualTo(44));
    expect(sendSize.height, tester.getSize(find.byType(ToolRowLayout)).height);
    final icon = tester.widget<Icon>(find.descendant(of: send, matching: find.byType(Icon)));
    expect(icon.icon, Icons.layers_outlined);
    expect(icon.size, ConversationActionStyle.iconSize);

    await tester.tap(send);
    await tester.pump();
    expect(sent, ['call-1']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile tool row keeps its one-line height and the wide send target', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    await tester.pumpWidget(
      _host(EventTile(event: _toolEvent(status: EventStatus.running))),
    );

    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    final rowHeight = tester.getSize(find.byType(ToolRowLayout)).height;
    expect(rowHeight, lessThanOrEqualTo(30));
    expect(tester.getSize(send).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(send).height, rowHeight);
  });

  testWidgets('a settled tool row keeps its pre-unified height and controls never add one', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);

    Future<double> heightOf(CanonicalEvent event, {double textScale = 1}) async {
      await tester.pumpWidget(
        _host(SingleChildScrollView(child: EventTile(event: event)), textScale: textScale),
      );
      return tester.getSize(find.byType(EventTile)).height;
    }

    expect(await heightOf(_toolEvent(runtimeMs: 400)), 28);
    expect(await heightOf(_toolEvent(status: EventStatus.running)), 28, reason: 'Send adds no height');
    expect(await heightOf(_backgroundEvent()), 28, reason: 'the mark and Stop add no height');
    expect(await heightOf(_toolEvent(runtimeMs: 400), textScale: 1.3), 29);
  });

  testWidgets('the duration keeps its own width at the row end and gives the rest to the title', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    tester.view.physicalSize = const Size(440, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    const longCommand =
        'echo a-very-long-command-argument-that-must-ellipsize-so-the-title-takes-every-available-pixel';

    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: EventTile(event: _toolEvent(runtimeMs: 400, command: longCommand)),
        ),
      ),
    );

    final layout = tester.getRect(find.byType(ToolRowLayout));
    final duration = tester.getRect(find.byKey(const Key('tool_header_runtime')));
    final titleSpace = tester.getSize(
      find.descendant(of: find.byType(ToolRowLayout), matching: find.byType(Flexible)).first,
    );
    expect(layout.right - duration.right, 0, reason: 'the duration ends on the row end edge');
    expect(
      titleSpace.width,
      closeTo(layout.width - duration.width - ToolRowMetrics.titleDurationGap, 0.01),
      reason: 'the title gets every pixel the duration does not use',
    );
    final runtime = tester.widget<Text>(find.byKey(const Key('tool_header_runtime')));
    expect(runtime.style?.fontFeatures, contains(const FontFeature.tabularFigures()));

    // No duration: nothing is reserved at the end.
    await tester.pumpWidget(
      _host(
        SingleChildScrollView(
          child: EventTile(event: _toolEvent(runtimeMs: null, command: longCommand)),
        ),
      ),
    );
    final noDurationLayout = tester.getRect(find.byType(ToolRowLayout));
    final noDurationTitle = tester.getSize(
      find.descendant(of: find.byType(ToolRowLayout), matching: find.byType(Flexible)).first,
    );
    expect(noDurationTitle.width, noDurationLayout.width);
  });

  testWidgets('phone edge taps reach Send, Stop and the interactive background mark', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final sent = <String>[];
    final cancelled = <String>[];
    var opened = 0;

    await tester.pumpWidget(
      _host(
        Padding(
          padding: const EdgeInsets.only(top: 100),
          child: EventTile(event: _toolEvent(status: EventStatus.running)),
        ),
        onSend: sent.add,
      ),
    );
    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    final sendRect = tester.getRect(send);
    await tester.tapAt(Offset(sendRect.center.dx, sendRect.top + 1));
    await tester.tapAt(Offset(sendRect.center.dx, sendRect.bottom - 1));
    await tester.pump();
    expect(sent, ['call-1', 'call-1']);

    await tester.pumpWidget(
      _host(
        Padding(
          padding: const EdgeInsets.only(top: 100),
          child: EventTile(event: _backgroundEvent()),
        ),
        onCancel: cancelled.add,
        openBackgroundTasks: () => opened++,
      ),
    );
    final stop = find.byKey(const Key('tool_cancel_call_call-1'));
    final stopRect = tester.getRect(stop);
    await tester.tapAt(Offset(stopRect.center.dx, stopRect.top + 1));
    await tester.tapAt(Offset(stopRect.center.dx, stopRect.bottom - 1));
    await tester.pump();
    expect(cancelled, ['call-1', 'call-1']);

    final mark = find.byKey(const Key('tool_open_background_tasks_call-1'));
    final markRect = tester.getRect(mark);
    await tester.tapAt(Offset(markRect.center.dx, markRect.top + 1));
    await tester.tapAt(Offset(markRect.center.dx, markRect.bottom - 1));
    await tester.pump();
    expect(opened, 2, reason: 'the whole interactive mark hit area opens the panel');
  });

  testWidgets('offline tool row disables send and stop and sends nothing', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final sent = <String>[];
    final cancelled = <String>[];
    await tester.pumpWidget(
      _host(
        EventTile(event: _toolEvent(status: EventStatus.running)),
        onSend: sent.add,
        online: false,
      ),
    );
    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    expect(tester.widget<IconButton>(send).onPressed, isNull);
    await tester.tap(send);
    await tester.pump();
    expect(sent, isEmpty);

    await tester.pumpWidget(
      _host(
        EventTile(event: _backgroundEvent()),
        onCancel: cancelled.add,
        online: false,
      ),
    );
    final stop = find.byKey(const Key('tool_cancel_call_call-1'));
    expect(tester.widget<IconButton>(stop).onPressed, isNull);
    await tester.tap(stop);
    await tester.pump();
    expect(cancelled, isEmpty);
  });

  testWidgets('a running event with terminal background metadata offers no send', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final sent = <String>[];
    await tester.pumpWidget(
      _host(
        EventTile(
          event: _toolEvent(
            status: EventStatus.running,
            metadata: const {
              'background': {
                'state': 'done',
                'task_id': 'task-done',
                'moved_at': '2026-01-01T12:00:30.000Z',
              },
            },
          ),
        ),
        onSend: sent.add,
      ),
    );
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
  });

  testWidgets('a long duration is not clipped in the row', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    await tester.pumpWidget(
      _host(
        EventTile(
          event: _toolEvent(runtimeMs: const Duration(hours: 12, minutes: 34, seconds: 56).inMilliseconds),
        ),
        textScale: 2.0,
      ),
    );
    final runtime = find.byKey(const Key('tool_header_runtime'));
    expect(runtime, findsOneWidget);
    expect(tester.widget<Text>(runtime).overflow, isNot(TextOverflow.ellipsis));
    expect(tester.takeException(), isNull);
  });

  testWidgets('the production host follows the Agent online state', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final device = DeviceConfig(id: 'agent-1', name: 'Mac', isOnline: false);
    final deviceCubit = _HostDeviceCubit(device);
    final capabilitiesCubit = _HostCapabilitiesCubit();
    final inputCubit = _HostInputCubit();
    addTearDown(() async {
      await deviceCubit.close();
      await capabilitiesCubit.close();
      await inputCubit.close();
    });

    Future<void> pumpHost() => tester.pumpWidget(
      MultiBlocProvider(
        providers: [
          BlocProvider<DeviceCubit>.value(value: deviceCubit),
          BlocProvider<DeviceCapabilitiesCubit>.value(value: capabilitiesCubit),
          BlocProvider<ConversationInputCubit>.value(value: inputCubit),
        ],
        child: MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: BackgroundToolControlsHost(
              deviceId: 'agent-1',
              child: EventTile(event: _toolEvent(status: EventStatus.running)),
            ),
          ),
        ),
      ),
    );

    await pumpHost();
    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    expect(tester.widget<IconButton>(send).onPressed, isNull);

    deviceCubit.setOnline(true);
    await tester.pump();
    expect(tester.widget<IconButton>(send).onPressed, isNotNull);
  });

  testWidgets('desktop foreground running row keeps an icon-only compact control', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    await tester.pumpWidget(
      _host(EventTile(event: _toolEvent(status: EventStatus.running))),
    );

    final send = find.byKey(const Key('tool_send_to_background_call-1'));
    expect(send, findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    final size = tester.getSize(send);
    expect(size.width, lessThanOrEqualTo(32));
    expect(size.height, lessThanOrEqualTo(32));
    expect(find.text('Send to background'), findsNothing);
    expect(find.byTooltip('Send to background'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('background running row has the tappable layers mark and only the stop control', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    var opened = 0;
    final cancelled = <String>[];
    await tester.pumpWidget(
      _host(
        EventTile(event: _backgroundEvent()),
        openBackgroundTasks: () => opened++,
        onCancel: cancelled.add,
      ),
    );

    final mark = find.byKey(const Key('tool_background_mark_task-12345678-abcd'));
    final open = find.byKey(const Key('tool_open_background_tasks_call-1'));
    final stop = find.byKey(const Key('tool_cancel_call_call-1'));
    expect(mark, findsOneWidget);
    expect(open, findsOneWidget);
    expect(stop, findsOneWidget);
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.textContaining('Background'), findsNothing);
    expect(find.textContaining('task-123'), findsNothing);
    expect(find.byIcon(Icons.layers), findsOneWidget);
    expect(find.byIcon(Icons.schedule_rounded), findsNothing);
    expect(tester.getSize(open).width, greaterThanOrEqualTo(44));
    expect(tester.getSize(open).height, tester.getSize(find.byType(ToolRowLayout)).height);
    expect(find.byTooltip('Stop'), findsOneWidget);
    final stopIcon = tester.widget<Icon>(find.descendant(of: stop, matching: find.byType(Icon)));
    expect(stopIcon.icon, Icons.stop_rounded);
    expect(stopIcon.size, ConversationActionStyle.iconSize);
    expect(stopIcon.color, ConversationActionStyle.iconColor(tester.element(stop)));
    expect(tester.getSize(stop).width, greaterThanOrEqualTo(44));

    await tester.tap(open);
    await tester.pump();
    expect(opened, 1);
    await tester.tap(stop);
    await tester.pump();
    expect(cancelled, ['call-1']);
  });

  for (final state in const ['running', 'awaiting_user']) {
    testWidgets('a moved $state task keeps the real time moving like the panel row', (tester) async {
      final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12, 0, 35));
      addTearDown(clock.dispose);
      await tester.pumpWidget(
        _host(EventTile(event: _backgroundEvent(state: state)), clock: clock),
      );

      // Counted from the call start (the move time when none was recorded) on
      // the one conversation clock, never the frozen time to the move.
      expect(find.byKey(const Key('tool_header_timer')), findsOneWidget);
      expect(find.text('5s'), findsOneWidget);

      clock.value = DateTime.utc(2026, 1, 1, 12, 0, 40);
      await tester.pump();
      expect(find.text('10s'), findsOneWidget);
    });
  }

  testWidgets('a moved waiting question keeps its mark and the same Stop', (tester) async {
    final cancelled = <String>[];
    await tester.pumpWidget(
      _host(
        EventTile(
          event: CanonicalEvent(
            id: 'ask-bg',
            kind: EventKind.toolCall,
            status: EventStatus.done,
            timestamp: DateTime.utc(2026, 1, 1, 12),
            toolCallId: 'call-ask',
            metadata: const {
              'background': {
                'state': 'awaiting_user',
                'task_id': 'task-12345678-abcd',
                'moved_at': '2026-01-01T12:00:30.000Z',
              },
            },
            tool: const {
              'name': 'system_ask_user',
              'input': '{"questions":[{"question":"Which mode?"}]}',
              'output': 'Still running in the background as task task-12345678-abcd.',
            },
          ),
        ),
        tools: const {'system_ask_user'},
        onCancel: cancelled.add,
      ),
    );

    // The moved question keeps the ordinary header, so it carries the same
    // mark and the same Stop as every other moved tool.
    expect(
      find.byKey(const Key('tool_background_mark_task-12345678-abcd')),
      findsOneWidget,
    );
    final stop = find.byKey(const Key('tool_cancel_call_call-ask'));
    expect(stop, findsOneWidget);
    expect(find.byKey(const Key('tool_send_to_background_call-ask')), findsNothing);
    expect(find.byTooltip('Stop'), findsOneWidget);
    // Its waiting card is unchanged, and because that card asks the question
    // the row itself stays collapsed until the reader opens it.
    expect(find.byKey(const Key('ask_user_waiting_for_answer')), findsNothing);
    expect(find.text('Waiting for your answer'), findsNothing);
    expect(find.text('Which mode?'), findsNothing);
    expect(find.textContaining('Still running in the background'), findsNothing);

    await tester.tap(find.byIcon(Icons.chevron_right));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('ask_user_waiting_for_answer')), findsOneWidget);
    expect(find.text('Waiting for your answer'), findsOneWidget);
    expect(find.text('Which mode?'), findsOneWidget);

    await tester.tap(stop);
    await tester.pump();
    expect(cancelled, ['call-ask']);
  });

  testWidgets('completed foreground row keeps only its duration and no background entry', (tester) async {
    await tester.pumpWidget(
      _host(EventTile(event: _toolEvent(runtimeMs: 400))),
    );

    expect(find.byKey(const Key('tool_header_runtime')), findsOneWidget);
    expect(find.text('0.4s'), findsOneWidget);
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_open_background_tasks_call-1')), findsNothing);
  });

  testWidgets('background_move false hides Send but keeps Stop of a moved task', (tester) async {
    await tester.pumpWidget(
      _host(
        EventTile(
          event: _toolEvent(
            status: EventStatus.running,
            metadata: const {'background_move': false},
          ),
        ),
      ),
    );
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);

    await tester.pumpWidget(
      _host(EventTile(event: _toolEvent(status: EventStatus.running))),
    );
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsOneWidget);

    await tester.pumpWidget(
      _host(
        EventTile(
          event: _toolEvent(
            metadata: const {
              'background_move': false,
              'background': {
                'state': 'running',
                'task_id': 'task-12345678-abcd',
                'moved_at': '2026-01-01T12:00:30.000Z',
              },
            },
          ),
        ),
        openBackgroundTasks: () {},
      ),
    );
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsOneWidget);
  });

  testWidgets('settled background row keeps the mark and open entry but no action', (tester) async {
    var opened = 0;
    final event = _toolEvent(
      runtimeMs: 1200,
      metadata: const {
        'background': {
          'state': 'done',
          'task_id': 'task-1',
          'moved_at': '2026-01-01T12:00:30.000Z',
        },
      },
    );
    await tester.pumpWidget(
      _host(EventTile(event: event), openBackgroundTasks: () => opened++),
    );

    expect(find.byKey(const Key('tool_background_mark_task-1')), findsOneWidget);
    expect(find.byKey(const Key('tool_open_background_tasks_call-1')), findsOneWidget);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    await tester.tap(find.byKey(const Key('tool_open_background_tasks_call-1')));
    await tester.pump();
    expect(opened, 1);
  });

  testWidgets('unsupported tool hides controls and keeps the mark as a quiet tooltip', (tester) async {
    await tester.pumpWidget(
      _host(
        EventTile(event: _backgroundEvent()),
        tools: const {'shell_execute'},
        openBackgroundTasks: () {},
      ),
    );
    // Rename the tool to one the Agent did not advertise.
    await tester.pumpWidget(
      _host(
        EventTile(
          event: _toolEvent(
            toolName: 'read_file',
            metadata: const {
              'background': {
                'state': 'running',
                'task_id': 'task-r',
                'moved_at': '2026-01-01T12:00:30.000Z',
              },
            },
          ),
        ),
        tools: const {'shell_execute'},
        openBackgroundTasks: () {},
      ),
    );

    expect(find.byKey(const Key('tool_background_mark_task-r')), findsOneWidget);
    expect(find.byKey(const Key('tool_open_background_tasks_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byTooltip('Background'), findsOneWidget);
    expect(find.byTooltip('Open background tasks'), findsNothing);

    await tester.pumpWidget(
      _host(
        EventTile(
          event: _toolEvent(toolName: 'read_file', status: EventStatus.running),
        ),
        tools: const {'shell_execute'},
      ),
    );
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsNothing);
    expect(find.byKey(const Key('tool_cancel_call_call-1')), findsNothing);
  });

  testWidgets('durations end on one line across foreground, background, and running rows', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12, 0, 3));
    addTearDown(clock.dispose);
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            EventTile(event: _toolEvent(id: 'done-1', runtimeMs: 400)),
            EventTile(
              event: _toolEvent(
                id: 'done-bg',
                runtimeMs: 1200,
                metadata: const {
                  'background': {
                    'state': 'done',
                    'task_id': 'task-done',
                    'moved_at': '2026-01-01T12:00:30.000Z',
                  },
                },
              ),
            ),
            EventTile(
              event: _toolEvent(
                id: 'running-1',
                status: EventStatus.running,
                metadata: const {
                  'started_at': '2026-01-01T12:00:00.000Z',
                },
              ),
            ),
          ],
        ),
        clock: clock,
      ),
    );

    final runtimes = find.byKey(const Key('tool_header_runtime'));
    expect(runtimes, findsNWidgets(2));
    final running = find.byKey(const Key('tool_header_timer'));
    expect(running, findsOneWidget);
    expect(find.text('3s'), findsOneWidget);
    final ends = [
      tester.getRect(runtimes.at(0)).right,
      tester.getRect(runtimes.at(1)).right,
      tester.getRect(running).right,
    ];
    expect(ends[1], closeTo(ends[0], 0.01));
    expect(ends[2], closeTo(ends[0], 0.01));
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsOneWidget);
  });

  testWidgets('start controls follow the tool name and the duration stays at the end in en and ar', (tester) async {
    AppPlatform.overrideIsMobile = false;
    addTearDown(() => AppPlatform.overrideIsMobile = null);
    double dx(Finder finder) => tester.getCenter(finder).dx;

    for (final locale in const [Locale('en'), Locale('ar')]) {
      final rtl = locale.languageCode == 'ar';
      final direction = rtl ? TextDirection.rtl : TextDirection.ltr;
      // Positive when [later] sits after [earlier] in the reading direction.
      double after(double later, double earlier) => rtl ? earlier - later : later - earlier;

      await tester.pumpWidget(
        _host(
          EventTile(
            event: _toolEvent(
              status: EventStatus.running,
              metadata: const {'started_at': '2026-01-01T12:00:00.000Z'},
            ),
          ),
          locale: locale,
          direction: direction,
        ),
      );
      final send = find.byKey(const Key('tool_send_to_background_call-1'));
      expect(send, findsOneWidget, reason: locale.languageCode);
      expect(after(dx(send), dx(find.byIcon(Icons.chevron_right))), greaterThan(0), reason: locale.languageCode);
      expect(
        after(dx(find.byKey(const Key('tool_header_timer'))), dx(send)),
        greaterThan(0),
        reason: 'the duration is the end side',
      );

      await tester.pumpWidget(
        _host(
          EventTile(
            event: _toolEvent(
              status: EventStatus.running,
              metadata: const {
                'started_at': '2026-01-01T12:00:00.000Z',
                'background': {
                  'state': 'running',
                  'task_id': 'task-12345678-abcd',
                  'moved_at': '2026-01-01T12:00:30.000Z',
                },
              },
            ),
          ),
          locale: locale,
          direction: direction,
        ),
      );
      final mark = find.byKey(const Key('tool_background_mark_task-12345678-abcd'));
      final stop = find.byKey(const Key('tool_cancel_call_call-1'));
      expect(mark, findsOneWidget, reason: locale.languageCode);
      expect(stop, findsOneWidget, reason: locale.languageCode);
      expect(after(dx(mark), dx(find.byIcon(Icons.chevron_right))), greaterThan(0), reason: locale.languageCode);
      expect(after(dx(stop), dx(mark)), greaterThan(0), reason: 'Stop follows the mark');
      expect(
        after(dx(find.byKey(const Key('tool_header_timer'))), dx(stop)),
        greaterThan(0),
        reason: 'the duration is the end side',
      );
    }
  });

  testWidgets('an Arabic tool row keeps an English detail question mark and ellipsis after its last word', (tester) async {
    RenderParagraph detailParagraph(String token) => tester
        .renderObjectList<RenderParagraph>(
          find.descendant(of: find.byType(ToolRowLayout), matching: find.byType(RichText)),
        )
        .firstWhere((paragraph) => paragraph.text.toPlainText().contains(token));
    Rect localBox(RenderParagraph paragraph, String part) {
      final plain = paragraph.text.toPlainText();
      final start = plain.indexOf(part);
      return paragraph
          .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: start + part.length))
          .first
          .toRect();
    }

    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 700,
          child: EventTile(event: _toolEvent(command: 'Which colour do you prefer?')),
        ),
        locale: const Locale('ar'),
        direction: TextDirection.rtl,
      ),
    );
    final question = detailParagraph('prefer');
    expect(
      localBox(question, '?').left,
      greaterThan(localBox(question, 'prefer').right - 1),
      reason: 'the question mark follows its last word instead of sitting at the left edge',
    );

    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 400,
          child: EventTile(
            event: _toolEvent(
              command: 'Stream 400 slow with a very long tail that has to ellipsize',
            ),
          ),
        ),
        locale: const Locale('ar'),
        direction: TextDirection.rtl,
      ),
    );
    final truncated = detailParagraph('Stream');
    expect(truncated.didExceedMaxLines, isTrue);
    expect(
      localBox(truncated, 'Stream').left,
      lessThan(5.0),
      reason: 'the ellipsis follows the last visible word instead of sitting before the detail',
    );
  });

  testWidgets('RTL titles keep the single-paragraph height and baseline, even in IntrinsicHeight', (tester) async {
    const word = 'تم التنفيذ: ';
    const titleKey = Key('measured-tool-title');
    const referenceKey = Key('single-paragraph-reference');
    const prefixStyle = TextStyle(fontWeight: FontWeight.w500);
    const detailStyle = TextStyle(fontWeight: FontWeight.w600);

    Future<void> pumpTitle(String detail, double width) => tester.pumpWidget(
      _host(
        Builder(builder: (context) {
          final spans = [TextSpan(text: word, style: prefixStyle), TextSpan(text: detail, style: detailStyle)];
          return SizedBox(
            width: width,
            child: Column(children: [
              IntrinsicHeight(child: ToolRowTitleText(textKey: titleKey, children: spans)),
              RichText(
                key: referenceKey,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                textDirection: TextDirection.rtl,
                text: TextSpan(style: ToolRowTitleText.baseStyle(context), children: spans),
              ),
            ]),
          );
        }),
        locale: const Locale('ar'),
        direction: TextDirection.rtl,
        fontFamily: 'Cairo',
      ),
    );

    final title = find.byKey(titleKey);
    final reference = find.byKey(referenceKey);
    for (final (detail, originalOrder) in const [
      ('echo hello', false),
      ('مرحبا', true),
      ('تم تشغيل dart', true),
      ('dart (الإصدار)', true),
      ('main.dart#L1-L2', false),
    ]) {
      await pumpTitle(detail, 340);
      expect(tester.getSize(title).height, tester.getSize(reference).height, reason: detail);
      final original = tester.renderObject<RenderParagraph>(reference);
      final referenceBaseline = original.getDryBaseline(original.constraints, TextBaseline.alphabetic)!;
      final parts = find.descendant(of: title, matching: find.byType(RichText), matchRoot: true);
      if (originalOrder) {
        expect(parts, findsOneWidget, reason: 'Arabic and mixed details keep the original paragraph order');
      }
      for (final paragraph in tester.renderObjectList<RenderParagraph>(parts)) {
        final baseline = paragraph.localToGlobal(Offset.zero).dy - tester.getTopLeft(title).dy +
            paragraph.getDryBaseline(paragraph.constraints, TextBaseline.alphabetic)!;
        expect(baseline, closeTo(referenceBaseline, 0.01), reason: detail);
      }
    }

    await pumpTitle('echo hello', 12);
    final parts = tester.renderObjectList<RenderParagraph>(
      find.descendant(of: title, matching: find.byType(RichText)),
    ).toList();
    expect(parts.first.size.width, 12);
    expect(parts.last.size.width, 0);
    expect(tester.takeException(), isNull);
  });

  group('generic tool fields view (task 934)', () {
    CanonicalEvent genericTool({
      required String toolName,
      Object? input,
      Object? output,
      EventStatus status = EventStatus.done,
      String id = 'fields-1',
      int? runtimeMs = 1500,
    }) => CanonicalEvent(
      id: id,
      kind: EventKind.toolCall,
      status: status,
      timestamp: DateTime.utc(2026, 1, 1, 12),
      runtimeMs: runtimeMs,
      tool: {'name': toolName, 'input': input, 'output': output},
    );

    CanonicalEvent bridgeCall({
      String name = 'mcp__clickup__clickup_get_task',
      Object? arguments,
      Object? input,
      Object? output,
      EventStatus status = EventStatus.done,
    }) => genericTool(
      toolName: 'tool_call',
      input: input ?? {'name': name, 'arguments': arguments},
      output: output,
      status: status,
    );

    Future<void> pumpOpen(
      WidgetTester tester,
      CanonicalEvent event, {
      Locale locale = const Locale('en'),
      TextDirection? direction,
      Size? size,
    }) async {
      if (size != null) {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);
      }
      await tester.pumpWidget(
        _host(
          SingleChildScrollView(
            child: EventTile(event: event, isExpanded: true),
          ),
          locale: locale,
          direction: direction,
        ),
      );
      await tester.pump();
    }

    String titleOf(WidgetTester tester) => tester
        .widget<RichText>(
          find
              .descendant(
                of: find.byType(ToolRowLayout),
                matching: find.byType(RichText),
              )
              .first,
        )
        .text
        .toPlainText();

    testWidgets('a bridge call shows the real service and tool with ordered fields instead of JSON', (
      tester,
    ) async {
      final event = bridgeCall(
        arguments: {
          'task_id': 'TASK-12',
          'include': ['comments'],
        },
        output: jsonEncode({
          'id': 'TASK-12',
          'name': 'Fix the login page',
          'status': {'status': 'in progress'},
          'assignees': [
            {'username': 'Sara'},
          ],
          'description': 'The button does not answer...',
        }),
      );
      await pumpOpen(tester, event);

      expect(titleOf(tester), 'ClickUp: Get Task  TASK-12');
      expect(titleOf(tester), isNot(contains('Tool Call')));
      expect(find.text('Task id'), findsOneWidget);
      expect(find.text('Include'), findsOneWidget);
      expect(find.text('comments'), findsOneWidget);
      expect(find.text('Name'), findsOneWidget);
      expect(find.text('Fix the login page'), findsOneWidget);
      expect(find.text('Status'), findsOneWidget);
      expect(find.text('in progress'), findsOneWidget);
      expect(find.text('Assignees'), findsOneWidget);
      expect(find.text('Sara'), findsOneWidget);
      expect(find.text('Description'), findsOneWidget);
      expect(find.text('The button does not answer...'), findsOneWidget);
      expect(find.text('Input Parameters'), findsNothing);
      expect(find.text('Output Result'), findsNothing);
      expect(find.textContaining('{'), findsNothing);
      expect(find.textContaining('"task_id"'), findsNothing);
    });

    testWidgets('a bridge input JSON string resolves complete and streaming calls', (tester) async {
      final complete = genericTool(
        toolName: 'tool_call',
        input: jsonEncode({
          'name': 'mcp__clickup__clickup_get_task',
          'arguments': {'task_id': 'TASK-12'},
        }),
        output: 'All good',
      );
      await pumpOpen(tester, complete);
      expect(titleOf(tester), 'ClickUp: Get Task  TASK-12');
      expect(find.text('Task id'), findsOneWidget);
      expect(find.text('TASK-12'), findsOneWidget);

      final streaming = genericTool(
        toolName: 'tool_call',
        input:
            '{"name": "mcp__clickup__clickup_get_task", "arguments": {"task_id": "TASK-12", "include": ["comm',
        status: EventStatus.running,
      );
      await pumpOpen(tester, streaming);
      expect(titleOf(tester), 'ClickUp: Get Task  TASK-12');
      expect(find.text('Input Parameters'), findsOneWidget);
      expect(find.text('Task id'), findsOneWidget);
      expect(find.text('TASK-12'), findsOneWidget);
      expect(find.text('Executing tool...'), findsOneWidget);
      expect(find.textContaining('"arguments"'), findsNothing);
    });

    testWidgets('a direct MCP call does not repeat the server name and unwraps content blocks', (
      tester,
    ) async {
      final event = genericTool(
        toolName: 'mcp__clickup__clickup_get_task',
        input: {
          'task_id': 'TASK-12',
          'include': ['comments'],
        },
        output: jsonEncode({
          'content': [
            {'type': 'text', 'text': 'Task TASK-12: Fix the login page'},
          ],
          'isError': false,
        }),
      );
      await pumpOpen(tester, event);

      expect(titleOf(tester), 'ClickUp: Get Task  TASK-12');
      expect(titleOf(tester), isNot(contains('Clickup')));
      expect(find.text('Task TASK-12: Fix the login page'), findsOneWidget);
      expect(find.textContaining('"content"'), findsNothing);
      expect(find.textContaining('"isError"'), findsNothing);
    });

    testWidgets('an internal tool uses the fields view with a rule-based main input', (tester) async {
      final event = genericTool(
        toolName: 'memory',
        input: {
          'action': 'add',
          'target': 'memory',
          'content': 'Always answer briefly',
        },
        output: 'Saved to project memory',
      );
      await pumpOpen(tester, event);

      expect(titleOf(tester), 'Memory  add');
      expect(find.text('Action'), findsOneWidget);
      expect(find.text('add'), findsOneWidget);
      expect(find.text('Target'), findsOneWidget);
      expect(find.text('memory'), findsOneWidget);
      expect(find.text('Content'), findsOneWidget);
      expect(find.text('Always answer briefly'), findsOneWidget);
      expect(find.text('Saved to project memory'), findsOneWidget);
      expect(find.textContaining('"action"'), findsNothing);
    });

    testWidgets('nested objects show a telling value or indented fields and a list is one line per item', (
      tester,
    ) async {
      final event = genericTool(
        toolName: 'mcp__clickup__get_task',
        input: {'task_id': 'TASK-12'},
        output: jsonEncode({
          'name': 'Fix the login page',
          'status': {'status': 'in progress'},
          'assignees': [
            {'username': 'Sara'},
            {'username': 'Omar'},
          ],
          'tags': ['bug', 'ui'],
          'meta': {'priority': 'high', 'story_points': 3},
        }),
      );
      await pumpOpen(tester, event);

      expect(titleOf(tester), 'ClickUp: Get Task  TASK-12');
      expect(find.text('Status'), findsOneWidget);
      expect(find.text('in progress'), findsOneWidget);
      expect(find.text('Sara'), findsOneWidget);
      expect(find.text('Omar'), findsOneWidget);
      expect(find.text('bug'), findsOneWidget);
      expect(find.text('ui'), findsOneWidget);
      expect(find.text('Priority'), findsOneWidget);
      expect(find.text('high'), findsOneWidget);
      expect(find.text('Story points'), findsOneWidget);
      expect(find.text('3'), findsOneWidget);
      expect(tester.getCenter(find.text('Sara')).dy, lessThan(tester.getCenter(find.text('Omar')).dy));
      expect(tester.getCenter(find.text('bug')).dy, lessThan(tester.getCenter(find.text('ui')).dy));
      expect(find.textContaining('{'), findsNothing);
      expect(find.textContaining('"'), findsNothing);
    });

    testWidgets('a plain or unparsable result is shown as text and long text uses the markdown renderer', (
      tester,
    ) async {
      await pumpOpen(
        tester,
        genericTool(
          toolName: 'memory',
          input: {'action': 'read'},
          output: '{not valid json',
        ),
      );
      expect(find.text('{not valid json'), findsOneWidget);
      expect(find.text('Input Parameters'), findsNothing);

      final longText =
          '${'A long descriptive line that explains the outcome. ' * 3}\n\n- first point\n- second point';
      await pumpOpen(
        tester,
        genericTool(
          toolName: 'memory',
          input: {'action': 'read'},
          output: longText,
        ),
      );
      expect(find.byType(AppMarkdownRenderer), findsOneWidget);
      await pumpOpen(tester, genericTool(
        toolName: 'memory', input: {'action': 'read'},
        output: '![preview](https://example.invalid/image.png)\n\n[visit](https://example.invalid/page)',
      ));
      expect(find.text('preview'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
      expect(tester.widget<AppMarkdownRenderer>(find.byType(AppMarkdownRenderer)).onTapLink, isNull);
    });

    testWidgets('Show original JSON switches to the raw input and output and back', (tester) async {
      final longValue = '${'a' * 3200} complete tail';
      final event = bridgeCall(
        arguments: {'task_id': 'TASK-12'},
        output: jsonEncode({'name': 'Fix the login page', 'description': longValue}),
      );
      await pumpOpen(tester, event);

      expect(find.text('Task id'), findsOneWidget);
      expect(find.text('Show original JSON'), findsOneWidget);
      await tester.ensureVisible(find.text('Show original JSON'));
      await tester.tap(find.text('Show original JSON'));
      await tester.pump();

      expect(find.text('Hide original JSON'), findsOneWidget);
      expect(find.text('Input Parameters'), findsOneWidget);
      expect(find.text('Output Result'), findsOneWidget);
      expect(find.text('''{
  "name": "mcp__clickup__clickup_get_task",
  "arguments": {
    "task_id": "TASK-12"
  }
}'''), findsOneWidget);
      expect(find.text('''{
  "name": "Fix the login page",
  "description": "$longValue"
}'''), findsOneWidget);
      expect(find.text('Task id'), findsNothing);

      await tester.ensureVisible(find.text('Hide original JSON'));
      await tester.tap(find.text('Hide original JSON'));
      await tester.pump();
      expect(find.text('Show original JSON'), findsOneWidget);
      expect(find.text('Task id'), findsOneWidget);
      expect(find.text('Input Parameters'), findsNothing);
    });

    testWidgets('the fields view fits a 360 px phone without overflow', (tester) async {
      await pumpOpen(
        tester,
        bridgeCall(
          arguments: {
            'task_id': 'TASK-12',
            'description':
                'A very long description that must wrap inside the value column at a phone width without overflowing the row.',
            'include': ['comments', 'attachments', 'custom_fields'],
          },
          output: jsonEncode({
            'name': 'Fix the login page',
            'description': 'The button does not answer on the first tap and the form stays open.',
          }),
        ),
        size: const Size(360, 800),
      );
      expect(tester.takeException(), isNull);
      expect(find.text('Task id'), findsOneWidget);

      await tester.tap(find.text('Show original JSON'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.text('Hide original JSON'));
      await tester.tap(find.text('Hide original JSON'));
      await tester.pump();
      expect(find.text('Show original JSON'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Arabic keeps field names at the start while values keep their own direction', (
      tester,
    ) async {
      const arabicValue = 'الزر لا يستجيب عند أول لمسة';
      await pumpOpen(
        tester,
        genericTool(
          toolName: 'mcp__clickup__get_task',
          input: {'task_id': 'TASK-12', 'description': arabicValue},
          output: 'تم',
        ),
        locale: const Locale('ar'),
        direction: TextDirection.rtl,
      );

      RenderParagraph paragraphOf(String part) => tester
          .renderObjectList<RenderParagraph>(
            find.descendant(of: find.byType(ToolRowLayout), matching: find.byType(RichText)),
          )
          .firstWhere((paragraph) => paragraph.text.toPlainText().contains(part));
      Rect boxOf(String part) {
        final paragraph = paragraphOf(part);
        final plain = paragraph.text.toPlainText();
        final start = plain.indexOf(part);
        final local = paragraph
            .getBoxesForSelection(TextSelection(baseOffset: start, extentOffset: start + part.length))
            .first
            .toRect();
        return local.shift(paragraph.localToGlobal(Offset.zero));
      }
      expect(boxOf('Get Task').left, greaterThan(boxOf('TASK-12').left));
      expect(find.text('عرض JSON الأصلي'), findsOneWidget);
      final label = find.text('Task id');
      final value = find.text('TASK-12');
      expect(label, findsOneWidget);
      expect(tester.getRect(label).left, lessThan(tester.getRect(value).left));
      expect(Directionality.of(tester.element(label)), TextDirection.ltr);
      expect(
        tester.widget<Text>(find.text(arabicValue)).textDirection,
        TextDirection.rtl,
      );

      await tester.tap(find.text('عرض JSON الأصلي'));
      await tester.pump();
      expect(find.text('إخفاء JSON الأصلي'), findsOneWidget);
      expect(find.text('معطيات الإدخال'), findsOneWidget);
      await tester.tap(find.text('إخفاء JSON الأصلي'));
      await tester.pump();
      expect(find.text('عرض JSON الأصلي'), findsOneWidget);
    });

    testWidgets('bridged shell retains send, stop, and the moved waiting body', (tester) async {
      CanonicalEvent shell(CanonicalEvent event) => event.copyWith(tool: {
        ...event.tool!,
        'name': 'tool_call',
        'input': {'name': 'shell_execute', 'arguments': event.toolInput},
      });
      String? action;
      await tester.pumpWidget(_host(
        EventTile(event: shell(_toolEvent(status: EventStatus.running)), isExpanded: true),
        onSend: (id) => action = id,
      ));
      final send = find.byKey(const Key('tool_send_to_background_call-1'));
      expect(send, findsOneWidget);
      await tester.tap(send);
      expect(action, 'call-1');
      await tester.pumpWidget(_host(
        EventTile(event: shell(_backgroundEvent(state: 'awaiting_user')), isExpanded: true),
        openBackgroundTasks: () {},
        onCancel: (id) => action = 'stop:$id',
      ));
      await tester.pump();
      expect(find.text('Waiting for you'), findsOneWidget);
      expect(find.text('Open background tasks'), findsOneWidget);
      final stop = find.byKey(const Key('tool_cancel_call_call-1'));
      expect(stop, findsOneWidget);
      await tester.tap(stop);
      expect(action, 'stop:call-1');
    });

    testWidgets('streamed and malformed arguments retain the bridge name and usable input', (tester) async {
      await pumpOpen(tester, bridgeCall(
        input: '{"name":"mcp__clickup__get_task","arguments":{"task_id":"TASK-12","flag":tru',
        status: EventStatus.running,
      ));
      expect(titleOf(tester), 'ClickUp: Get Task  TASK-12');
      expect(find.text('Task id'), findsOneWidget);
      await pumpOpen(tester, bridgeCall(arguments: 'not valid JSON'));
      expect(titleOf(tester), 'ClickUp: Get Task');
      expect(find.text('not valid JSON'), findsOneWidget);
      await pumpOpen(tester, bridgeCall(arguments: {'taskId': 'TASK-12', 'values': [null, false, 7]}));
      expect(find.text('Task id'), findsOneWidget);
      expect(find.text('—'), findsOneWidget);
      expect(find.text('false'), findsOneWidget);
      expect(find.text('7'), findsOneWidget);
    });

    testWidgets('large result trees stay bounded and fit a phone', (tester) async {
      final branch = List.filled(8, List.filled(8, List.filled(8, 'leaf')));
      await pumpOpen(tester, genericTool(
        toolName: 'memory',
        input: {'action': 'read'},
        output: {'entries': branch},
      ), size: const Size(360, 800));
      expect(find.text('leaf').evaluate().length, lessThan(150));
      expect(tester.takeException(), isNull);
      await pumpOpen(tester, genericTool(
        toolName: 'memory',
        input: {'action': 'read'},
        output: {'outer': {'middle': {'inner': {'one': true, 'two': 7}}, 'other': null}},
      ));
      expect(tester.takeException(), isNull);
    });

    testWidgets('bridged web keeps the fetched page without auto-loading Markdown images', (tester) async {
      await pumpOpen(tester, bridgeCall(
        name: 'web_fetch',
        arguments: {'urls': ['https://example.invalid/page']},
        output: {'results': [{'url': 'https://example.invalid/page', 'result': '![preview](https://example.invalid/image.png)'}]},
      ));
      expect(find.byType(WebToolTile), findsOneWidget);
      expect(find.text('preview'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });

    testWidgets('a bridged file tool keeps its own file view', (tester) async {
      final event = bridgeCall(
        input: {'name': 'file_read', 'arguments': {'path': '/repo/notes.md'}},
        output: jsonEncode({
          'type': 'text',
          'file': {'content': '![file preview](https://example.invalid/image.png)'},
        }),
      );
      await pumpOpen(tester, event);

      expect(find.byType(FileToolTile), findsOneWidget);
      expect(titleOf(tester), 'Read: notes.md');
      expect(find.text('file preview'), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    });
  });
}
