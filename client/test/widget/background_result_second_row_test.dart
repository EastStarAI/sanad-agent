import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/stores/canonical_timeline_reconciler.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/tool_presentation_helper.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/ask_user_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/generic_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

/// Task 897: a finished background tool appears again as the same ordinary
/// tool row, at the place where its result arrived, for shell_execute,
/// system_request_secret and system_ask_user - live and after a reload.
void main() {
  const movedAt = '2026-12-23T10:00:30.000Z';
  const resultAt = '2026-12-23T10:01:00.000Z';
  const taskId = 'task-second';
  const callId = 'call-second';
  final mapper = UnifiedDeviceMapper();

  Map<String, dynamic> callInput(String tool) => switch (tool) {
    'shell_execute' => {'command': 'echo second'},
    'system_request_secret' => {
      'reason': 'The deploy needs a token',
      'fields': [
        {'name': 'DEPLOY_TOKEN', 'label': 'Deploy token'},
      ],
    },
    _ => {
      'questions': [
        {'question': 'Which mode?'},
      ],
    },
  };

  String entryText(String tool, String answer) => tool == 'shell_execute'
      ? 'Background task $taskId finished.\nTool: shell_execute\nOutput:\n$answer'
      : answer;

  Map<String, dynamic> entryMetadata(String tool, String status) => {
    'message_id': 'background:$taskId',
    'origin_kind': 'background_result',
    'background_task_id': taskId,
    'background_task_status': status,
    'background_tool_name': tool,
    'background_tool_arguments': callInput(tool),
    // The whole run, carried from the task's settlement: the move result above
    // records only the 2.5 s to detach, never this.
    'background_runtime_ms': 9000,
    'received_at': resultAt,
  };

  List<CanonicalEvent> liveEvents(String tool, String answer, {String status = 'done'}) => [
    mapper.mapLiveEvent({
      'event': 'tool_use',
      'payload': {
        'session_id': 's1',
        'tool_call_id': callId,
        'tool': tool,
        'input': callInput(tool),
        'status': 'running',
        'timestamp': '2026-12-23T10:00:00.000Z',
      },
    })!,
    mapper.mapLiveEvent({
      'event': 'tool_result',
      'payload': {
        'session_id': 's1',
        'tool_call_id': callId,
        'tool': tool,
        'output': 'Still running in the background as task $taskId.',
        'status': 'done',
        'isError': false,
        'runtime_ms': 2500,
        'timestamp': movedAt,
        'background': {'state': 'running', 'task_id': taskId, 'moved_at': movedAt},
      },
    })!,
    mapper.mapLiveEvent({
      'event': 'background_result',
      'payload': {
        'session_id': 's1',
        'content': entryText(tool, answer),
        'timestamp': resultAt,
        'message_id': 'background:$taskId',
        'origin_kind': 'background_result',
        'background_task_id': taskId,
        'background_task_status': status,
        'metadata': entryMetadata(tool, status),
      },
    })!,
  ];

  List<CanonicalEvent> historyEvents(String tool, String answer, {String status = 'done'}) => mapper.mapHistory([
    {
      'id': 'h1',
      'event_id': 'h1',
      'session_id': 's1',
      'type': 'tool_use',
      'tool_call_id': callId,
      'tool': tool,
      'input': callInput(tool),
      'status': 'done',
      'created_at': '2026-12-23T10:00:00.000Z',
    },
    {
      'id': 'h2',
      'event_id': 'h2',
      'session_id': 's1',
      'type': 'tool_result',
      'tool_call_id': callId,
      'tool': tool,
      'output': 'Still running in the background as task $taskId.',
      'status': 'done',
      'isError': false,
      'runtime_ms': 2500,
      'background': {'state': 'delivered', 'task_id': taskId, 'moved_at': movedAt},
      'created_at': movedAt,
    },
    {
      'id': 'h3',
      'event_id': 'h3',
      'session_id': 's1',
      'type': 'background_result',
      'content': entryText(tool, answer),
      'created_at': resultAt,
      'message_id': 'background:$taskId',
      'metadata': entryMetadata(tool, status),
    },
  ]);

  final answerOf = {
    'shell_execute': 'second output',
    'system_request_secret': 'Stored 1 secret: DEPLOY_TOKEN',
    'system_ask_user': jsonEncode([
      {'question': 'Which mode?', 'answer': 'Fast'},
    ]),
  };

  Widget host(CanonicalEvent event) => MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(body: EventTile(event: event)),
  );

  for (final tool in const ['shell_execute', 'system_request_secret', 'system_ask_user']) {
    testWidgets('$tool appears again with its result, live and after reload', (tester) async {
      final answer = answerOf[tool]!;
      final live = projectConversationTimeline(CanonicalTimelineReconciler.fold(liveEvents(tool, answer)));
      final reloaded = projectConversationTimeline(CanonicalTimelineReconciler.fold(historyEvents(tool, answer)));

      for (final timeline in [live, reloaded]) {
        if (tool == 'shell_execute') {
          expect(timeline.single.isToolGroup, isTrue);
          expect(timeline.single.events, hasLength(2));
        } else {
          expect(timeline, hasLength(2));
          expect(timeline.last.isToolGroup, isFalse);
        }
      }
      final liveSecond = live.last.events.last;
      final reloadedSecond = reloaded.last.events.last;
      expect(liveSecond.id, reloadedSecond.id);
      expect(liveSecond.isBackgroundResult, isFalse);
      expect(liveSecond.kind, EventKind.toolCall);
      expect(liveSecond.toolName, tool);
      expect(liveSecond.toolInput, callInput(tool));
      expect(liveSecond.status, EventStatus.done);
      expect(liveSecond.runtimeMs, 9000);
      expect(liveSecond.toolOutput, reloadedSecond.toolOutput);

      await tester.pumpWidget(host(liveSecond));
      if (tool != 'system_ask_user') {
        await tester.tap(find.byType(InkWell).first);
        await tester.pumpAndSettle();
      }
      switch (tool) {
        case 'shell_execute':
          expect(find.byType(TerminalToolTile), findsOneWidget);
          expect(find.text(answer), findsOneWidget);
          expect(
            find.text('Finished in the background: echo second', findRichText: true),
            findsOneWidget,
          );
        case 'system_request_secret':
          expect(find.byType(GenericToolTile), findsOneWidget);
          expect(find.textContaining(answer), findsOneWidget);
        default:
          expect(find.byType(AskUserToolTile), findsOneWidget);
          expect(find.text('Fast'), findsOneWidget);
      }
    });
  }

  testWidgets('an entry whose call is outside the loaded window still names the tool', (tester) async {
    final entry = liveEvents('shell_execute', 'second output').last;
    final items = projectConversationTimeline([entry]);

    expect(items, hasLength(1));
    final event = items.single.event;
    expect(event.isBackgroundResult, isFalse);
    expect(event.toolName, 'shell_execute');
    expect(event.toolInput, {'command': 'echo second'});
    expect(event.toolOutput, 'second output');

    await tester.pumpWidget(host(event));
    await tester.tap(find.byType(InkWell).first);
    await tester.pumpAndSettle();
    expect(find.byType(TerminalToolTile), findsOneWidget);
  });

  test('an entry that carries only its tool identity has no duration', () {
    final entry = CanonicalEvent(
      id: 'background:task-solo',
      kind: EventKind.informational,
      status: EventStatus.done,
      timestamp: DateTime.utc(2026, 12, 23, 10, 1),
      metadata: const {
        'origin_kind': 'background_result',
        'background_task_id': 'task-solo',
        'background_task_status': 'done',
        'background_tool_name': 'shell_execute',
        'background_tool_arguments': {'command': 'echo solo'},
      },
    );

    final event = projectConversationTimeline([entry]).single.event;
    expect(event.toolName, 'shell_execute');
    expect(event.toolInput, {'command': 'echo solo'});
    expect(event.runtimeMs, isNull);
  });

  testWidgets('a cancelled question shows its outcome, never an answer', (tester) async {
    final events = liveEvents(
      'system_ask_user',
      jsonEncode([
        {'question': 'Which mode?', 'answer': 'Fast'},
      ]),
      status: 'cancelled',
    );
    final second = projectConversationTimeline(
      CanonicalTimelineReconciler.fold(events),
    )[1].event;
    expect(second.status, EventStatus.cancelled);

    await tester.pumpWidget(host(second));

    expect(find.text('Background task cancelled'), findsOneWidget);
    expect(find.text('Fast'), findsNothing);
  });

  test('the finished terminal title says Finished in the background, other outcomes keep their words', () {
    final en = lookupAppLocalizations(const Locale('en'));
    final ar = lookupAppLocalizations(const Locale('ar'));

    CanonicalEvent resultOf(String token) =>
        projectConversationTimeline([liveEvents('shell_execute', 'x', status: token).last]).single.event;

    final done = resultOf('done');
    expect(ToolPresentationHelper.displayToolTitle(done, l10n: en), 'Finished in the background');
    expect(
      ToolPresentationHelper.displayToolTitle(done, l10n: ar, isArabic: true),
      'انتهى في الخلفية',
    );
    expect(ToolPresentationHelper.displayToolTitle(resultOf('error'), l10n: en), 'Ran');
    expect(ToolPresentationHelper.displayToolTitle(resultOf('cancelled'), l10n: en), 'Cancelled');
    expect(ToolPresentationHelper.displayToolTitle(resultOf('timedOut'), l10n: en), 'Ran');
  });

  test('terminal tokens use the ordinary tool states', () {
    for (final (token, status) in const [
      ('done', EventStatus.done),
      ('error', EventStatus.error),
      ('cancelled', EventStatus.cancelled),
      ('timedOut', EventStatus.error),
      ('interrupted', EventStatus.error),
    ]) {
      final entry = liveEvents('shell_execute', 'x', status: token).last;
      final event = projectConversationTimeline([entry]).single.event;
      expect(event.status, status, reason: token);
    }
  });
}
