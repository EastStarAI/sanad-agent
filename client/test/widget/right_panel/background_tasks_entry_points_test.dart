import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_clock_scope.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/background_tool_controls.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/features/right_panel/presentation/tabs/background_tasks_menu_entry.dart';
import 'package:sanad_client/features/right_panel/presentation/widgets/background_tasks_status_indicator.dart';
import 'package:sanad_client/l10n/app_localizations.dart';
import 'package:sanad_client/shared/widgets/copy_button.dart';
import 'package:sanad_client/utils/app_platform.dart';

import '../../helpers/right_panel_registry.dart';

CanonicalEvent movedCall({String command = 'sleep 10'}) => CanonicalEvent(
  id: 'tool-background-1',
  kind: EventKind.toolCall,
  status: EventStatus.done,
  timestamp: DateTime.utc(2026, 1, 1, 12),
  toolCallId: 'call-1',
  tool: {
    'name': 'shell_execute',
    'input': {'command': command},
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
    String command = 'sleep 10',
    Locale locale = const Locale('en'),
    TextDirection textDirection = TextDirection.ltr,
    double textScale = 1.0,
    ValueNotifier<DateTime>? clock,
  }) => MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: Directionality(textDirection: textDirection, child: child!),
    ),
    home: Scaffold(
      body: RightPanelOpenIntent(
        openFile: null,
        openBackgroundTasks: openBackgroundTasks,
        child: BackgroundToolControlsScope(
          backgroundCapableTools: capable ? const {'shell_execute'} : const {},
          onSendToBackground: (id) async {},
          onCancelToolCall: (id) async => onCancel?.call(id),
          child: clock == null
              ? EventTile(event: movedCall(command: command))
              : ConversationClockScope(
                  clock: clock,
                  child: EventTile(event: movedCall(command: command)),
                ),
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

  for (final (label, locale, direction) in const [
    ('English LTR', Locale('en'), TextDirection.ltr),
    ('Arabic RTL', Locale('ar'), TextDirection.rtl),
  ]) {
    testWidgets('background mark fits at 320 px with 2x text in $label', (tester) async {
      tester.view.physicalSize = const Size(320, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);
      final clock = ValueNotifier<DateTime>(DateTime.utc(2026, 1, 1, 12, 0, 31));
      addTearDown(clock.dispose);

      await tester.pumpWidget(
        rowHost(
          capable: true,
          openBackgroundTasks: () {},
          locale: locale,
          textDirection: direction,
          textScale: 2.0,
          clock: clock,
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('tool_background_mark_task-1')), findsOneWidget);
      expect(find.byIcon(Icons.layers), findsOneWidget);
      expect(find.byKey(const Key('tool_background_task_id_task-1')), findsNothing);
      expect(find.byKey(const Key('tool_background_moved_at_task-1')), findsNothing);
      expect(find.textContaining('task-1'), findsNothing);
    });
  }

  testWidgets('wide row keeps a long command ellipsized on one line with mark and controls', (tester) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    const longCommand =
        'echo very-long-command-argument-that-must-ellipsize-on-a-single-wide-row-0123456789abcdef0123456789abcdef';
    await tester.pumpWidget(
      rowHost(
        capable: true,
        openBackgroundTasks: () {},
        command: longCommand,
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final title = find.byType(RichText).first;
    final mark = find.byKey(const Key('tool_background_mark_task-1'));
    final open = find.byKey(const Key('tool_open_background_tasks_call-1'));
    final stop = find.byKey(const Key('tool_cancel_call_call-1'));

    expect(mark, findsOneWidget);
    expect(tester.getCenter(mark).dy, closeTo(tester.getCenter(title).dy, 8));
    expect(tester.getCenter(open).dy, closeTo(tester.getCenter(title).dy, 8));
    expect(tester.getCenter(stop).dy, closeTo(tester.getCenter(title).dy, 8));
    expect(tester.getTopLeft(mark).dx, greaterThanOrEqualTo(tester.getBottomRight(title).dx));
  });

  testWidgets('phone mark and stop keep their wide targets inside the row with unchanged glyph size', (tester) async {
    AppPlatform.overrideIsMobile = true;
    addTearDown(() => AppPlatform.overrideIsMobile = null);

    await tester.pumpWidget(rowHost(capable: true, openBackgroundTasks: () {}));

    final rowHeight = tester.getSize(find.byType(ToolRowLayout)).height;
    for (final key in const [
      Key('tool_open_background_tasks_call-1'),
      Key('tool_cancel_call_call-1'),
    ]) {
      final button = find.byKey(key);
      final size = tester.getSize(button);
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, rowHeight);
      final icon = tester.widget<Icon>(
        find.descendant(of: button, matching: find.byType(Icon)),
      );
      expect(icon.size, ConversationActionStyle.iconSize);
    }
  });

  testWidgets('the status indicator names only the non-zero counts and opens on tap', (tester) async {
    var opened = 0;
    Widget host({required int running, required int waiting}) => MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: BackgroundTasksStatusIndicator(
          runningCount: running,
          waitingCount: waiting,
          onTap: () => opened++,
        ),
      ),
    );

    await tester.pumpWidget(host(running: 2, waiting: 3));
    expect(
      tester.widget<Text>(find.byKey(const Key('background_tasks_status_indicator_running_count'))).data,
      '2',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('background_tasks_status_indicator_waiting_count'))).data,
      '3',
    );
    expect(find.byTooltip('2 running in the background, 3 waiting for you'), findsOneWidget);

    await tester.pumpWidget(host(running: 0, waiting: 3));
    expect(find.byKey(const Key('background_tasks_status_indicator_running_count')), findsNothing);
    expect(
      tester.widget<Text>(find.byKey(const Key('background_tasks_status_indicator_waiting_count'))).data,
      '3',
    );
    expect(find.byTooltip('3 waiting for you'), findsOneWidget);

    await tester.pumpWidget(host(running: 1, waiting: 0));
    expect(
      tester.widget<Text>(find.byKey(const Key('background_tasks_status_indicator_running_count'))).data,
      '1',
    );
    expect(find.byKey(const Key('background_tasks_status_indicator_waiting_count')), findsNothing);
    expect(find.byTooltip('1 running in the background'), findsOneWidget);
    expect(find.byIcon(Icons.layers), findsOneWidget);
    expect(find.byIcon(Icons.sync_rounded), findsNothing);

    await tester.tap(find.byKey(const Key('background_tasks_status_indicator')));
    expect(opened, 1);
  });

  testWidgets('the status indicator is Arabic and RTL', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: BackgroundTasksStatusIndicator(
            runningCount: 2,
            waitingCount: 3,
            onTap: () {},
          ),
        ),
      ),
    );

    expect(
      tester.widget<Text>(find.byKey(const Key('background_tasks_status_indicator_running_count'))).data,
      '2',
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('background_tasks_status_indicator_waiting_count'))).data,
      '3',
    );
    expect(find.byTooltip('2 يعمل في الخلفية، 3 بانتظارك'), findsOneWidget);
    expect(
      Directionality.of(tester.element(find.byKey(const Key('background_tasks_status_indicator')))),
      TextDirection.rtl,
    );
  });

  for (final (label, includeSession, includeCapabilities, expectedType) in const [
    ('SessionCubit', false, true, 'SessionCubit'),
    ('DeviceCapabilitiesCubit', true, false, 'DeviceCapabilitiesCubit'),
  ]) {
    testWidgets('agentAdvertisesBackgroundTools throws when $label alone is missing', (tester) async {
      Object? caught;
      await tester.pumpWidget(
        withRightPanelMenuScopes(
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
          deviceId: 'device-1',
          backgroundCapable: true,
          includeSession: includeSession,
          includeCapabilities: includeCapabilities,
        ),
      );
      expect(caught, isA<ProviderNotFoundException>());
      expect(caught.toString(), contains(expectedType));
    });
  }
}
