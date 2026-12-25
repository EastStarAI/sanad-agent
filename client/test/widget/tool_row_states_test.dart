import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';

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
  ValueNotifier<DateTime>? clock,
}) {
  Widget body = RightPanelOpenIntent(
    openFile: (_) {},
    openBackgroundTasks: openBackgroundTasks,
    child: BackgroundToolControlsScope(
      backgroundCapableTools: tools,
      onSendToBackground: (id) async => onSend?.call(id),
      onCancelToolCall: (id) async => onCancel?.call(id),
      child: child,
    ),
  );
  if (clock != null) body = ConversationClockScope(clock: clock, child: body);
  return MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: body),
  );
}

void main() {
  testWidgets('mobile foreground running row has only the layers send control at a large touch target', (tester) async {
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
    expect(sendSize.height, greaterThanOrEqualTo(44));
    final icon = tester.widget<Icon>(find.descendant(of: send, matching: find.byType(Icon)));
    expect(icon.icon, Icons.layers_outlined);
    expect(icon.size, ConversationActionStyle.iconSize);

    await tester.tap(send);
    await tester.pump();
    expect(sent, ['call-1']);
    expect(tester.takeException(), isNull);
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
    expect(tester.getSize(open).height, greaterThanOrEqualTo(44));
    expect(find.byTooltip('Stop'), findsOneWidget);
    final stopIcon = tester.widget<Icon>(find.descendant(of: stop, matching: find.byType(Icon)));
    expect(stopIcon.icon, Icons.stop_rounded);
    expect(stopIcon.size, ConversationActionStyle.iconSize);
    expect(stopIcon.color, Theme.of(tester.element(stop)).colorScheme.error);
    expect(tester.getSize(stop).width, greaterThanOrEqualTo(44));

    await tester.tap(open);
    await tester.pump();
    expect(opened, 1);
    await tester.tap(stop);
    await tester.pump();
    expect(cancelled, ['call-1']);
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

  testWidgets('durations align in one column across foreground, background, and running rows', (tester) async {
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
    final xs = [
      tester.getCenter(runtimes.at(0)).dx,
      tester.getCenter(runtimes.at(1)).dx,
      tester.getCenter(running).dx,
    ];
    expect(xs[1], closeTo(xs[0], 0.01));
    expect(xs[2], closeTo(xs[0], 0.01));
    expect(find.byKey(const Key('tool_send_to_background_call-1')), findsOneWidget);
  });
}
