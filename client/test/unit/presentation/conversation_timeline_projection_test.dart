import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/domain/stores/canonical_timeline_reconciler.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/timeline_expansion_state.dart';

void main() {
  group('projectConversationTimeline', () {
    test('keeps one completed tool standalone and groups from the second', () {
      final first = _tool('first', 'file_read');
      final second = _tool('second', 'shell_execute');

      final one = projectConversationTimeline([first]);
      expect(one, hasLength(1));
      expect(one.single.isToolGroup, isFalse);

      final two = projectConversationTimeline([first, second]);
      expect(two, hasLength(1));
      expect(two.single.isToolGroup, isTrue);
      expect(two.single.id, first.id);
      expect(two.single.events, [first, second]);
    });

    test('hidden reasoning does not split one visible tool run across pages', () {
      final first = _tool('first', 'file_write');
      final second = _tool('second', 'file_edit');
      final third = _tool('third', 'shell_execute');
      final boundaryReasoning = CanonicalEvent(
        id: 'reasoning-before-page-boundary',
        kind: EventKind.reasoning,
        text: 'continue with the next tool',
        timestamp: DateTime.utc(2026, 9, 1),
      );
      final firstPage = projectConversationTimeline([
        first,
        boundaryReasoning,
      ]);
      final items = projectConversationTimeline(
        [
          first,
          boundaryReasoning,
          second,
          CanonicalEvent(
            id: 'reasoning-after-page-boundary',
            kind: EventKind.reasoning,
            text: 'verify with another tool',
            timestamp: DateTime.utc(2026, 9, 1),
          ),
          third,
        ],
        previousItems: firstPage,
      );

      expect(firstPage.single.isToolGroup, isFalse);
      expect(items, hasLength(1));
      expect(items.single.isToolGroup, isTrue);
      expect(items.single.events, [first, second, third]);
    });

    test('ask-user and running tools split completed groups', () {
      final items = projectConversationTimeline([
        _tool('done-1', 'file_read'),
        _tool('done-2', 'file_edit'),
        _tool('ask', 'system_ask_user'),
        _tool('done-3', 'web_search'),
        _tool('running', 'shell_execute', status: EventStatus.running),
        _tool('done-4', 'web_fetch'),
        _tool('done-5', 'skill_load'),
      ]);

      expect(items, hasLength(3));
      expect(items[0].events.map((event) => event.id), ['done-1', 'done-2']);
      expect(items[1].event.id, 'ask');
      expect(items[2].events.map((event) => event.id), [
        'done-3',
        'running',
        'done-4',
        'done-5',
      ]);
    });

    test('groups every running batch item from the second tool onward', () {
      final items = projectConversationTimeline([
        _tool('running-1', 'file_read', status: EventStatus.running),
        _tool('running-2', 'file_edit', status: EventStatus.running),
        _tool('running-3', 'shell_execute', status: EventStatus.running),
      ]);

      expect(items, hasLength(1));
      expect(items.single.isToolGroup, isTrue);
      expect(items.single.events.map((event) => event.id), [
        'running-1',
        'running-2',
        'running-3',
      ]);
    });

    test('moves the latest batch tool into the group when it completes', () {
      final items = projectConversationTimeline([
        _tool('done-1', 'file_read'),
        _tool('done-2', 'file_edit'),
      ]);

      expect(items, hasLength(1));
      expect(items.single.isToolGroup, isTrue);
      expect(items.single.events.map((event) => event.id), [
        'done-1',
        'done-2',
      ]);
    });

    test('reuses unchanged projected items and summaries by identity', () {
      final events = [
        _tool('first', 'file_read'),
        _tool('second', 'web_search'),
        CanonicalEvent(
          id: 'answer',
          kind: EventKind.finalAnswer,
          text: 'done',
          timestamp: DateTime.utc(2026, 8, 14),
        ),
      ];
      final firstProjection = projectConversationTimeline(events);
      final secondProjection = projectConversationTimeline(
        List<CanonicalEvent>.from(events),
        previousItems: firstProjection,
      );

      expect(identical(secondProjection[0], firstProjection[0]), isTrue);
      expect(identical(secondProjection[1], firstProjection[1]), isTrue);
    });

    test('hides a running ask-user event completely', () {
      final items = projectConversationTimeline([
        _tool(
          'ask-running',
          'system_ask_user',
          status: EventStatus.running,
        ),
      ]);

      expect(items, isEmpty);
    });

    test('activity is gated and always projects at the current tail', () {
      final events = [
        CanonicalEvent(
          id: 'user',
          kind: EventKind.userMessage,
          text: 'start',
          timestamp: DateTime.utc(2026, 8, 16),
        ),
        _tool('old-1', 'file_read'),
        _tool('old-2', 'file_edit'),
        _tool('ask', 'system_ask_user'),
        CanonicalEvent(
          id: 'reasoning',
          kind: EventKind.reasoning,
          status: EventStatus.running,
          text: 'checking the next action carefully',
          runId: 'run-1',
          timestamp: DateTime.utc(2026, 8, 16),
        ),
      ];

      final inactive = projectConversationTimeline(events);
      expect(inactive.any((item) => item.isActivity), isFalse);

      final active = projectConversationTimeline(
        events,
        activityEligible: true,
      );
      expect(active.last.isActivity, isTrue);
      expect(active.last.activity!.kind, ConversationActivityKind.reasoning);
      expect(active[active.length - 2].event.id, 'ask');
    });

    test('retains confirmed activity through a temporary standalone tool', () {
      final user = CanonicalEvent(
        id: 'user',
        kind: EventKind.userMessage,
        text: 'start',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      final reasoning = CanonicalEvent(
        id: 'reasoning',
        kind: EventKind.reasoning,
        status: EventStatus.running,
        text: 'checking the next action carefully',
        runId: 'run-1',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      final previous = projectConversationTimeline(
        [user, reasoning],
        activityEligible: true,
      );

      final next = projectConversationTimeline(
        [
          user,
          _tool(
            'tool-1',
            'file_read',
            status: EventStatus.running,
            runId: 'run-1',
          ),
        ],
        previousItems: previous,
        activityEligible: true,
      );

      expect(next[next.length - 2].event.id, 'tool-1');
      expect(identical(next.last, previous.last), isTrue);
    });

    test('puts skill loads first while retaining terminal run wording', () {
      final summary = projectConversationTimeline([
        _tool('terminal', 'shell_execute'),
        _tool('skill-1', 'skill_load'),
        _tool('skill-2', 'skill_load'),
        _tool('web', 'web_search'),
      ]).single.toolSummary!;

      expect(
        summary.headerMetrics.map((metric) => '${metric.value}${metric.suffix}'),
        ['2 skill loads', '1 terminal run', '1 web search'],
      );
    });

    test('counts viewed pictures but never shown or generated ones', () {
      final summary = projectConversationTimeline([
        _tool('view-1', 'view_image'),
        _tool('view-2', 'view_image'),
        _tool('show-1', 'show_image'),
        _tool('gen-1', 'generate_image'),
        _tool('terminal', 'shell_execute'),
      ]).single.toolSummary!;

      expect(
        summary.headerMetrics.map((metric) => '${metric.value}${metric.suffix}'),
        ['2 view images', '1 terminal run'],
      );
    });

    test('aggregates MCP tools by server instead of individual operation', () {
      final summary = projectConversationTimeline([
        _tool('github-search', 'mcp__github__search_repositories'),
        _tool('github-issue', 'mcp__github__get_issue'),
        _tool('clickup-task', 'mcp__clickup__get_task'),
      ]).single.toolSummary!;

      expect(summary.toolCounts, {
        'github tool': 2,
        'clickup tool': 1,
      });
      expect(
        summary.headerMetrics.map((metric) => '${metric.value}${metric.suffix}'),
        ['2 github tools', '1 clickup tool'],
      );
    });

    test('aggregates kinds unique files and line changes', () {
      final items = projectConversationTimeline([
        _tool(
          'read-1',
          'file_read',
          input: const {'path': r'lib\same.dart'},
        ),
        _tool(
          'read-2',
          'file_read',
          input: const {'path': 'lib/same.dart'},
        ),
        _tool(
          'edit-1',
          'file_edit',
          input: const {
            'path': 'lib/changed.dart',
            'old_string': 'old\nline',
            'new_string': 'new\nline\nadded',
          },
        ),
        _tool(
          'edit-2',
          'file_edit',
          status: EventStatus.error,
          input: const {'path': 'lib/changed.dart'},
          output: const {'patch': '-removed\n+added'},
        ),
        _tool('terminal', 'shell_execute'),
        _tool('web', 'web_search'),
      ]);

      final summary = items.single.toolSummary!;
      expect(summary.toolCounts, {
        'file read': 2,
        'file edit': 2,
        'terminal run': 1,
        'web search': 1,
      });
      expect(summary.readFiles, {'lib/same.dart'});
      expect(summary.modifiedFiles, {'lib/changed.dart'});
      expect(summary.addedLines, 4);
      expect(summary.removedLines, 3);
      expect(summary.activitySegments, [
        '2 file reads',
        '2 file edits',
        '1 terminal run',
        '1 web search',
      ]);
    });

    test('resolveCurrentActivity returns running tool activity when active', () {
      final user = CanonicalEvent(
        id: 'user-1',
        kind: EventKind.userMessage,
        text: 'run command',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      final runningTool = _tool(
        'tool-shell',
        'shell_execute',
        status: EventStatus.running,
        input: {'command': 'ls', 'description': 'Listing files'},
      );

      final activity = resolveCurrentActivity([user, runningTool], activityEligible: true);
      expect(activity, isNotNull);
      expect(activity!.kind, ConversationActivityKind.runningTool);
      expect(activity.event!.id, 'tool-shell');
    });

    test('resolveLatestToolDescription extracts description from latest tool', () {
      final user = CanonicalEvent(
        id: 'user-1',
        kind: EventKind.userMessage,
        text: 'run commands',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      final tool1 = _tool(
        'tool-1',
        'shell_execute',
        input: {'command': 'pwd', 'description': 'Checking working directory'},
      );
      final tool2 = _tool(
        'tool-2',
        'shell_execute',
        status: EventStatus.running,
        input: {'command': 'cat file.txt', 'description': 'Reading file content'},
      );

      final desc = resolveLatestToolDescription([user, tool1, tool2]);
      expect(desc, 'Reading file content');
    });

    test('resolveLatestToolDescription returns null when tool execution is completed', () {
      final user = CanonicalEvent(
        id: 'user-1',
        kind: EventKind.userMessage,
        text: 'run commands',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      final tool1 = _tool(
        'tool-1',
        'shell_execute',
        status: EventStatus.done,
        input: {'command': 'pwd', 'description': 'Checking working directory'},
      );

      final desc = resolveLatestToolDescription([user, tool1]);
      expect(desc, isNull);
    });

    test('resolveConversationIsRtl correctly detects Arabic user message', () {
      final userAr = CanonicalEvent(
        id: 'user-ar',
        kind: EventKind.userMessage,
        text: 'مرحبا، كيف حالك؟',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      expect(resolveConversationIsRtl([userAr]), isTrue);

      final userEn = CanonicalEvent(
        id: 'user-en',
        kind: EventKind.userMessage,
        text: 'Hello, how are you?',
        timestamp: DateTime.utc(2026, 8, 16),
      );
      expect(resolveConversationIsRtl([userEn]), isFalse);
    });

    test('a finished background tool joins the tool run where it arrived and keeps its call identity', () {
      final first = _tool(
        'tool_call-bg',
        'shell_execute',
        toolCallId: 'call-bg',
        input: const {'command': 'sleep 5'},
        output: 'Still running in the background as task task-bg.',
        metadata: {
          'background': {
            'state': 'running',
            'task_id': 'task-bg',
            'moved_at': '2026-12-23T10:00:30.000Z',
          },
        },
      );
      final second = CanonicalEvent(
        id: 'background:task-bg',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'Background task task-bg finished.',
        toolCallId: 'call-bg',
        timestamp: DateTime.utc(2026, 12, 23, 10, 1),
        metadata: {
          'message_id': 'background:task-bg',
          'origin_kind': 'background_result',
          'background_task_id': 'task-bg',
          'background_task_status': 'done',
        },
      );
      final foreground = _tool('tool_call-fg', 'file_read', toolCallId: 'call-fg');

      final items = projectConversationTimeline([first, second, foreground]);
      expect(items, hasLength(1));
      expect(items.single.isToolGroup, isTrue);
      expect(items.single.events, hasLength(3));
      expect(items.single.events[0], first);
      expect(items.single.events[1].id, 'background:task-bg:result');
      expect(items.single.events[1].isBackgroundResult, isFalse);
      expect(items.single.events[1].toolCallId, 'call-bg');
      expect(items.single.events[2], foreground);

      final sibling = _tool(
        'tool_call-2',
        'file_edit',
        toolCallId: 'call-2',
        input: const {'path': 'lib/a.dart'},
      );
      final before = projectConversationTimeline([first, sibling]);
      final expansion = TimelineExpansionState();
      expansion.toggleToolGroup(before.single, true);
      expansion.toggleEvent(first.id, true);
      final grouped = projectConversationTimeline([first, sibling, second], previousItems: before);
      expect(grouped, hasLength(1));
      expect(grouped.single.id, before.single.id);
      expect(expansion.isToolGroupExpanded(grouped.single), isTrue);
      expect(expansion.isEventExpanded(grouped.single.events.first), isTrue);
      expansion.toggleToolGroup(before.single, false);
      expect(expansion.isToolGroupExpanded(grouped.single), isFalse);
      expect(grouped.single.isToolGroup, isTrue);
      expect(grouped.single.events, hasLength(3));
      expect(grouped.single.events[0], first);
      expect(grouped.single.events[1], sibling);
      expect(grouped.single.events[2].id, 'background:task-bg:result');
      expect(
        grouped.single.toolSummary!.toolCounts.values.fold<int>(0, (sum, v) => sum + v),
        3,
      );
      expect(
        grouped.single.toolSummary!.headerMetrics.fold<int>(0, (sum, m) => sum + m.value),
        3,
      );
    });

    test('a group holding a viewed picture starts closed and follows the user choice', () {
      final expansion = TimelineExpansionState();
      final shell = _tool('shell-1', 'shell_execute');
      CanonicalEvent picture(EventStatus status) => CanonicalEvent(
        id: 'view-1',
        kind: EventKind.toolCall,
        status: status,
        sessionId: 'session-1',
        tool: {
          'name': 'view_image',
          if (status == EventStatus.done)
            'media': {
              'media_id': List.filled(64, 'a').join(),
              'name': 'view-image.png',
              'mime_type': 'image/png',
              'width': 1,
              'height': 1,
              'availability': 'available',
            },
        },
        timestamp: DateTime.utc(2026, 12, 23, 10, 1),
      );

      final running = projectConversationTimeline([
        shell,
        picture(EventStatus.running),
      ]).single;
      expect(running.isToolGroup, isTrue);
      expect(
        expansion.isToolGroupExpanded(running),
        isFalse,
        reason: 'a running view_image never opens its group',
      );

      final arrived = projectConversationTimeline([
        shell,
        picture(EventStatus.done),
      ], previousItems: [running]).single;
      expect(arrived.isToolGroup, isTrue);
      expect(
        expansion.isToolGroupExpanded(arrived),
        isFalse,
        reason: 'the viewed picture arriving does not open the group',
      );

      expansion.toggleToolGroup(arrived, true);
      final updated = projectConversationTimeline([
        shell,
        picture(EventStatus.done),
        _tool('shell-2', 'shell_execute'),
      ], previousItems: [arrived]).single;
      expect(
        expansion.isToolGroupExpanded(updated),
        isTrue,
        reason: 'a group the user opened stays as the user left it',
      );

      final firstToolWasOpened = TimelineExpansionState()..toggleEvent(shell.id, true);
      expect(firstToolWasOpened.isToolGroupExpanded(arrived), isFalse);

      final screenshotGroup = projectConversationTimeline([
        shell,
        _tool('shot-1', 'system_screenshot'),
      ]).single;
      expect(TimelineExpansionState().isToolGroupExpanded(screenshotGroup), isTrue);

      final plain = projectConversationTimeline([
        _tool('read-a', 'file_read'),
        _tool('read-b', 'file_read'),
      ]).single;
      expect(expansion.isToolGroupExpanded(plain), isFalse);
      expansion.toggleEvent('read-a', true);
      expect(
        expansion.isToolGroupExpanded(plain),
        isTrue,
        reason: 'the other existing group-opening rule is unchanged',
      );
    });

    test('a background result the Client cannot name stays standalone', () {
      final unnamed = CanonicalEvent(
        id: 'background:task-x',
        kind: EventKind.userMessage,
        status: EventStatus.done,
        text: 'Background task task-x finished.',
        timestamp: DateTime.utc(2026, 12, 23, 10, 1),
        metadata: const {
          'origin_kind': 'background_result',
          'background_task_id': 'task-x',
          'background_task_status': 'done',
        },
      );
      final items = projectConversationTimeline([unnamed]);
      expect(items, hasLength(1));
      expect(items.single.isToolGroup, isFalse);
      expect(items.single.id, 'background:task-x');
    });

    test('machine background result never overrides Arabic RTL detection or turn start', () {
      final userAr = CanonicalEvent(
        id: 'user-ar',
        kind: EventKind.userMessage,
        text: 'شغّل الأمر في الخلفية',
        timestamp: DateTime.utc(2026, 12, 23, 10),
      );
      final runningTool = _tool(
        'tool_call-fg',
        'file_read',
        status: EventStatus.running,
        input: {'description': 'Reading config'},
      );
      final machineEntry = CanonicalEvent(
        id: 'background:task-1',
        kind: EventKind.userMessage,
        text: 'Background task task-1 finished.',
        timestamp: DateTime.utc(2026, 12, 23, 10, 1),
        metadata: {
          'message_id': 'background:task-1',
          'origin_kind': 'background_result',
          'background_task_id': 'task-1',
          'background_task_status': 'done',
        },
      );

      expect(resolveConversationIsRtl([userAr, machineEntry]), isTrue);
      expect(resolveLatestToolDescription([userAr, runningTool, machineEntry]), 'Reading config');
    });

    test('UnifiedDeviceMapper maps live and reloaded background appearances identically', () {
      final mapper = UnifiedDeviceMapper();
      final liveEvents = <CanonicalEvent>[
        mapper.mapLiveEvent({
          'event': 'tool_use',
          'payload': {
            'session_id': 's1',
            'tool_call_id': 'call-bg',
            'tool': 'shell_execute',
            'input': {'command': 'sleep 5'},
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
            'output': 'Still running in the background as task task-bg.',
            'status': 'done',
            'isError': false,
            'timestamp': '2026-12-23T10:00:30.000Z',
            'background': {
              'state': 'running',
              'task_id': 'task-bg',
              'moved_at': '2026-12-23T10:00:30.000Z',
            },
          },
        })!,
        mapper.mapLiveEvent({
          'event': 'user_message',
          'payload': {
            'session_id': 's1',
            'content': 'Background task task-bg finished.',
            'timestamp': '2026-12-23T10:01:00.000Z',
            'metadata': {
              'message_id': 'background:task-bg',
              'origin_kind': 'background_result',
              'background_task_id': 'task-bg',
              'background_task_status': 'done',
            },
          },
        })!,
      ];

      final reloadedEvents = mapper.mapHistory([
        {
          'id': 'hist-1',
          'event_id': 'hist-1',
          'session_id': 's1',
          'type': 'tool_use',
          'tool_call_id': 'call-bg',
          'tool': 'shell_execute',
          'input': {'command': 'sleep 5'},
          'status': 'done',
          'created_at': '2026-12-23T10:00:00.000Z',
        },
        {
          'id': 'hist-2',
          'event_id': 'hist-2',
          'session_id': 's1',
          'type': 'tool_result',
          'tool_call_id': 'call-bg',
          'tool': 'shell_execute',
          'output': 'Still running in the background as task task-bg.',
          'status': 'done',
          'isError': false,
          'background': {
            'state': 'delivered',
            'task_id': 'task-bg',
            'moved_at': '2026-12-23T10:00:30.000Z',
          },
          'created_at': '2026-12-23T10:00:30.000Z',
        },
        {
          'id': 'hist-3',
          'event_id': 'hist-3',
          'session_id': 's1',
          'type': 'user_message',
          'content': 'Background task task-bg finished.',
          'created_at': '2026-12-23T10:01:00.000Z',
          'metadata': {
            'message_id': 'background:task-bg',
            'origin_kind': 'background_result',
            'background_task_id': 'task-bg',
            'background_task_status': 'done',
          },
        },
      ]);

      final liveFolded = CanonicalTimelineReconciler.fold(liveEvents);
      final reloadedFolded = CanonicalTimelineReconciler.fold(reloadedEvents);
      final merged = CanonicalTimelineReconciler.mergeAuthoritativeSlice(liveFolded, reloadedFolded);

      for (final timeline in [liveFolded, reloadedFolded, merged]) {
        final items = projectConversationTimeline(timeline);
        expect(items, hasLength(1));
        expect(items.single.isToolGroup, isTrue);
        expect(items.single.events, hasLength(2));
        final moved = items.single.events[0];
        expect(moved.id, 'tool_call-bg');
        expect(moved.kind, EventKind.toolCall);
        expect(moved.background?.taskId, 'task-bg');
        expect(moved.background?.movedAt, DateTime.utc(2026, 12, 23, 10, 0, 30));

        // The finished tool appears again as the same ordinary tool row, at the
        // place where its result arrived, never as the machine entry itself.
        final result = items.single.events[1];
        expect(result.id, 'background:task-bg:result');
        expect(result.kind, EventKind.toolCall);
        expect(result.isBackgroundResult, isFalse);
        expect(result.toolName, 'shell_execute');
        expect(result.toolInput, {'command': 'sleep 5'});
        expect(result.toolOutput, 'Background task task-bg finished.');
      }
    });
  });

  group('generate_image stands outside the tool group', () {
    test('ordinary tools group as if generated calls were absent', () {
      final items = projectConversationTimeline([
        _tool('read', 'file_read'),
        _generateImage('gen-1'),
        _tool('shell', 'shell_execute'),
      ]);

      expect(items, hasLength(2));
      expect(items[0].isToolGroup, isTrue);
      expect(items[0].events.map((event) => event.id), ['read', 'shell']);
      expect(items[0].toolSummary!.toolCounts.keys, isNot(contains('generate image')));
      expect(items[1].isGeneratedPictures, isTrue);
      expect(items[1].events.map((event) => event.id), ['gen-1']);
    });

    test('interleaved generated calls collect in call order beside the one group', () {
      final items = projectConversationTimeline([
        _generateImage('gen-1'),
        _tool('read', 'file_read'),
        _generateImage('gen-2'),
        _tool('shell', 'shell_execute'),
        _generateImage('gen-3'),
      ]);

      expect(items, hasLength(2));
      expect(items[0].isToolGroup, isTrue);
      expect(items[0].events.map((event) => event.id), ['read', 'shell']);
      expect(items[1].isGeneratedPictures, isTrue);
      expect(items[1].events.map((event) => event.id), ['gen-1', 'gen-2', 'gen-3']);
    });

    test('view_image and file_read keep their shared group around a generated call', () {
      final items = projectConversationTimeline([
        _tool('view', 'view_image'),
        _generateImage('gen-1'),
        _tool('read', 'file_read'),
      ]);

      expect(items, hasLength(2));
      expect(items[0].isToolGroup, isTrue);
      expect(items[0].events.map((event) => event.id), ['view', 'read']);
      expect(items[1].isGeneratedPictures, isTrue);
    });

    test('a failed generated picture stays outside too and keeps its place', () {
      final items = projectConversationTimeline([
        _generateImage('gen-1'),
        _generateImage('gen-2', status: EventStatus.error, error: 'quota reached'),
        _generateImage('gen-3'),
      ]);

      expect(items, hasLength(1));
      expect(items.single.isGeneratedPictures, isTrue);
      expect(items.single.events.map((event) => event.id), ['gen-1', 'gen-2', 'gen-3']);
      expect(items.single.events[1].isError, isTrue);
    });

    test('a running generated call needs positive execution evidence, not a missing card', () {
      final start = _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: false);
      final started = _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: true);
      final shell = _tool('shell', 'shell_execute');

      final before = projectConversationTimeline([shell, start]);
      expect(before.single.isToolGroup, isTrue);
      expect(before.single.events.map((event) => event.id), ['shell', 'gen-1']);

      final asAsk = projectConversationTimeline(
        [shell, start],
        pendingCards: [_permissionCard('req-1', toolCallId: 'call-gen-1')],
      );
      expect(asAsk.where((item) => item.isGeneratedPictures), isEmpty);
      expect(asAsk[0].events.map((event) => event.id), ['shell', 'gen-1']);

      final executing = projectConversationTimeline([shell, started]);
      expect(executing, hasLength(2));
      expect(executing[0].events.map((event) => event.id), ['shell']);
      expect(executing[1].isGeneratedPictures, isTrue);
      expect(executing[1].events.map((event) => event.id), ['gen-1']);
    });

    test('a cancelled generated call keeps its outside place without moving siblings', () {
      final items = projectConversationTimeline([
        _generateImage('gen-1'),
        _generateImage('gen-2', status: EventStatus.cancelled),
        _generateImage('gen-3'),
      ]);

      expect(items, hasLength(1));
      expect(items.single.isGeneratedPictures, isTrue);
      expect(items.single.events.map((event) => event.id), ['gen-1', 'gen-2', 'gen-3']);
      expect(items.single.events[1].status, EventStatus.cancelled);
    });

    test('history events with a string input project the same as live ones', () {
      final history = _generateImage('gen-1', rawInput: '{"prompt":"forest","size":"portrait"}');
      final live = _generateImage('gen-1', input: const {'prompt': 'forest', 'size': 'portrait'});

      final historyItems = projectConversationTimeline([history]);
      final liveItems = projectConversationTimeline([live]);

      expect(historyItems.single.isGeneratedPictures, isTrue);
      expect(liveItems.single.isGeneratedPictures, isTrue);
      expect(historyItems.single.events.single.id, liveItems.single.events.single.id);
    });

    test('a reopened running call carrying the history marker reserves its frame', () {
      final items = projectConversationTimeline([
        _generateImage('gen-1', status: EventStatus.running, toolCallId: 'call-gen-1', executionStarted: true),
      ], includeActivityItem: false);

      expect(items.where((item) => item.isGeneratedPictures), hasLength(1));
    });

    test('a reopened cancelled call stays outside like the live one', () {
      final items = projectConversationTimeline([
        _generateImage('gen-1'),
        _generateImage('gen-2', status: EventStatus.cancelled),
      ], includeActivityItem: false);

      expect(items, hasLength(1));
      expect(items.single.isGeneratedPictures, isTrue);
      expect(items.single.events.map((event) => event.id), ['gen-1', 'gen-2']);
    });
  });

  group('show_image stands outside the tool group', () {
    test('two shown pictures form one outside row and never count in the title', () {
      final items = projectConversationTimeline([
        _tool('read', 'file_read'),
        _showImage('show-1'),
        _showImage('show-2'),
        _tool('shell', 'shell_execute'),
      ]);
      expect(items, hasLength(2));
      expect(items[0].isToolGroup, isTrue);
      expect(items[0].events.map((event) => event.id), ['read', 'shell']);
      expect(items[0].toolSummary!.toolCounts.keys, isNot(contains('show image')));
      expect(items[1].isGeneratedPictures, isTrue);
      expect(items[1].events.map((event) => event.id), ['show-1', 'show-2']);
    });

    test('a failed shown picture stays inside the group', () {
      final items = projectConversationTimeline([
        _tool('read', 'file_read'),
        _showImage('show-1', status: EventStatus.error, error: 'not found'),
        _tool('shell', 'shell_execute'),
      ]);
      expect(items, hasLength(1));
      expect(items.single.isToolGroup, isTrue);
      expect(items.single.events.map((event) => event.id), ['read', 'show-1', 'shell']);
      expect(items.single.toolSummary!.toolCounts.keys, isNot(contains('show image')));
    });

    test('a running shown picture needs execution evidence to stand outside', () {
      final waiting = _showImage('show-1', status: EventStatus.running, executionStarted: false);
      final started = _showImage('show-1', status: EventStatus.running, executionStarted: true);
      expect(
        projectConversationTimeline([_tool('read', 'file_read'), waiting]).single.isToolGroup,
        isTrue,
      );
      final executing = projectConversationTimeline([_tool('read', 'file_read'), started]);
      expect(executing, hasLength(2));
      expect(executing[1].isGeneratedPictures, isTrue);
    });
  });
}

CanonicalEvent _showImage(
  String id, {
  EventStatus status = EventStatus.done,
  String? error,
  bool executionStarted = true,
}) {
  return CanonicalEvent(
    id: id,
    kind: EventKind.toolCall,
    status: status,
    text: error ?? '',
    tool: {
      'name': 'show_image',
      'input': const {'path': '/workspace/shot.png'},
      if (status == EventStatus.done) 'output': 'The picture is shown to the user.',
      if (status == EventStatus.done)
        'media': {
          'media_id': 'b' * 64,
          'name': 'view-image.png',
          'mime_type': 'image/png',
          'width': 800,
          'height': 600,
          'availability': 'available',
        },
      if (error != null) 'isError': true,
      if (status == EventStatus.running && executionStarted) 'execution_started': true,
    },
    timestamp: DateTime.utc(2026, 12, 31),
  );
}

CanonicalEvent _generateImage(
  String id, {
  EventStatus status = EventStatus.done,
  String? toolCallId,
  String? error,
  Map<String, dynamic>? input,
  String? rawInput,
  bool executionStarted = true,
}) {
  return CanonicalEvent(
    id: id,
    toolCallId: toolCallId,
    kind: EventKind.toolCall,
    status: status,
    text: error ?? '',
    tool: {
      'name': 'generate_image',
      'input': rawInput ?? input ?? const {'prompt': 'forest', 'size': 'square'},
      if (status == EventStatus.done) 'output': 'Generated image (1024×1024, image/png, quality low, size square).',
      if (status == EventStatus.done)
        'media': {
          'media_id': 'a' * 64,
          'name': 'view-image.png',
          'mime_type': 'image/png',
          'width': 1024,
          'height': 1024,
          'availability': 'available',
        },
      if (error != null) 'isError': true,
      if (status == EventStatus.running && executionStarted) 'execution_started': true,
    },
    timestamp: DateTime.utc(2026, 12, 31),
  );
}

DeviceSuspendedRequest _permissionCard(String requestId, {required String toolCallId}) => DeviceSuspendedRequest(
  requestId: requestId,
  sessionId: 'session-1',
  toolCallId: toolCallId,
  toolName: 'generate_image',
  permissionClass: 'image_generation',
  scope: 'once',
  workspaceId: null,
  workspaceName: null,
  workspacePath: null,
  toolInput: const {'prompt': 'forest'},
  tool: const {},
);

CanonicalEvent _tool(
  String id,
  String name, {
  EventStatus status = EventStatus.done,
  Map<String, dynamic>? input,
  Object? output,
  String? runId,
  String? toolCallId,
  Map<String, dynamic>? metadata,
}) {
  return CanonicalEvent(
    id: id,
    runId: runId,
    toolCallId: toolCallId,
    kind: EventKind.toolCall,
    status: status,
    tool: {
      'name': name,
      if (input != null) 'input': input,
      if (output != null) 'output': output,
    },
    metadata: metadata,
    timestamp: DateTime.utc(2026, 8, 14),
  );
}
