import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/data/repositories/conversation_media_byte_cache.dart';
import 'package:sanad_client/features/conversations/data/repositories/view_image_media_repository.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/terminal_tool_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_group_tile.dart';
import 'package:sanad_client/features/right_panel/presentation/right_panel_open_intent.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  testWidgets('completed ask-user renders content without generic tool header', (
    tester,
  ) async {
    final event = CanonicalEvent(
      id: 'ask-complete',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      tool: {
        'name': 'system_ask_user',
        'input': {
          'questions': [
            {'question': 'Choose one'},
          ],
        },
        'output': jsonEncode([
          {'question': 'Choose one', 'answer': 'First'},
        ]),
      },
      timestamp: DateTime.utc(2026, 8, 14),
    );

    await tester.pumpWidget(_app(EventTile(event: event)));

    expect(find.text('Choose one'), findsOneWidget);
    expect(find.text('First'), findsOneWidget);
    expect(find.textContaining('Ask:'), findsNothing);
  });

  testWidgets('running ask-user renders no timeline chrome', (tester) async {
    final event = _tool(
      'ask-running',
      'system_ask_user',
      status: EventStatus.running,
    );

    await tester.pumpWidget(_app(EventTile(event: event)));

    expect(find.textContaining('Ask'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('terminal result without input unwraps output in terminal tile', (
    tester,
  ) async {
    final event = _tool(
      'terminal-result-first',
      'shell_execute',
      output: jsonEncode({
        'isError': false,
        'output': '153 104.0 180.0\n/tmp/result.jsonl\n',
      }),
    );

    await tester.pumpWidget(
      _app(EventTile(event: event, isExpanded: true)),
    );

    expect(find.byType(TerminalToolTile), findsOneWidget);
    expect(
      find.text('153 104.0 180.0\n/tmp/result.jsonl\n'),
      findsOneWidget,
    );
    expect(find.text('Output Result'), findsNothing);
    expect(find.textContaining('"isError"'), findsNothing);
  });

  testWidgets('terminal tool with description displays intent instead of raw command', (
    tester,
  ) async {
    final event = _tool(
      'terminal-with-desc',
      'shell_execute',
      input: {
        'command': 'launchctl load /path/to/daemon.plist',
        'description': 'Starting background daemon',
      },
    );

    await tester.pumpWidget(_app(EventTile(event: event)));

    expect(
      find.text('Ran: Starting background daemon', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.text('Ran: launchctl load /path/to/daemon.plist', findRichText: true),
      findsNothing,
    );
  });

  testWidgets('the group counts bridged and direct calls under the real service', (tester) async {
    final item = projectConversationTimeline([
      _tool('direct', 'mcp__clickup__get_task'),
      _tool('bridged', 'tool_call', input: {
        'name': 'mcp__clickup__get_task',
        'arguments': {'task_id': 'TASK-12'},
      }),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(item));

    expect(find.text('2 clickup tools'), findsOneWidget);
    expect(find.text('1 tool call'), findsNothing);
  });

  testWidgets('group reuses tool styling and caps its independent scroll body', (
    tester,
  ) async {
    final item = projectConversationTimeline([
      _tool(
        'terminal-1',
        'shell_execute',
        output: List.generate(80, (index) => 'first $index').join('\n'),
      ),
      _tool(
        'terminal-2',
        'shell_execute',
        output: List.generate(80, (index) => 'second $index').join('\n'),
      ),
      for (var index = 3; index <= 20; index++) _tool('terminal-$index', 'shell_execute', output: 'done'),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(item));

    expect(find.text('20 terminal runs'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('20 terminal runs')).style?.fontWeight,
      FontWeight.normal,
    );
    final titleRect = tester.getRect(find.text('20 terminal runs'));
    final chevronRect = tester.getRect(
      find.byKey(const Key('tool_group_chevron_terminal-1')),
    );
    expect(chevronRect.left - titleRect.right, lessThanOrEqualTo(8));
    expect(find.textContaining('Tool uses:'), findsNothing);
    expect(find.textContaining('first 79'), findsNothing);
    expect(find.byKey(const Key('tool_group_body_terminal-1')), findsNothing);

    await tester.tap(find.byKey(const Key('tool_group_header_terminal-1')));
    await tester.pumpAndSettle();

    expect(find.text('20 terminal runs'), findsOneWidget);
    expect(find.textContaining('first 79'), findsNothing);
    final body = find.byKey(const Key('tool_group_body_terminal-1'));
    expect(body, findsOneWidget);
    final contentPadding = tester.widget<Padding>(
      find.byKey(const Key('tool_group_content_padding_terminal-1')),
    );
    expect(
      contentPadding.padding,
      const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
    );
    final scrollFinder = find.byKey(
      const Key('tool_group_scroll_terminal-1'),
    );
    expect(tester.getSize(scrollFinder).height, lessThanOrEqualTo(500));

    final scrollView = tester.widget<SingleChildScrollView>(scrollFinder);
    expect(scrollView.controller, isNotNull);
    expect(scrollView.controller!.position.maxScrollExtent, greaterThan(0));
    expect(
      scrollView.controller!.offset,
      moreOrLessEquals(
        scrollView.controller!.position.maxScrollExtent,
        epsilon: 1,
      ),
    );
  });

  testWidgets('a grouped file row opens its own path once', (tester) async {
    final opened = <String>[];
    final item = projectConversationTimeline([
      _tool(
        'read-a',
        'file_read',
        input: {'path': 'lib/a.dart'},
        output: jsonEncode({
          'type': 'text',
          'file': {'content': 'a'},
        }),
      ),
      _tool(
        'read-b',
        'file_read',
        input: {'path': 'lib/b.dart'},
        output: jsonEncode({
          'type': 'text',
          'file': {'content': 'b'},
        }),
      ),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(item, onOpenFile: opened.add));
    await tester.tap(find.byKey(const Key('tool_group_header_read-a')));
    await tester.pumpAndSettle();
    for (var index = 0; index < 2; index++) {
      final child = find.byType(EventTile).at(index);
      await tester.tap(
        find.descendant(of: child, matching: find.byType(InkWell)).first,
      );
      await tester.pumpAndSettle();
      final openButton = find.descendant(
        of: child,
        matching: find.byKey(const Key('file_tool_open_btn')),
      );
      await tester.ensureVisible(openButton);
      await tester.tap(openButton);
      await tester.pump();
    }

    expect(opened, ['lib/a.dart', 'lib/b.dart']);
  });

  testWidgets('group and child expansion survive parent rebuilds', (tester) async {
    final item = projectConversationTimeline([
      _tool('terminal-a', 'shell_execute', output: 'first output'),
      _tool('terminal-b', 'shell_execute', output: 'second output'),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(item));
    await tester.tap(find.byKey(const Key('tool_group_header_terminal-a')));
    await tester.pumpAndSettle();

    final firstChildHeader = find.descendant(
      of: find.byType(EventTile).first,
      matching: find.byType(InkWell),
    );
    await tester.tap(firstChildHeader);
    await tester.pumpAndSettle();
    expect(find.text('first output'), findsOneWidget);

    await tester.pumpWidget(_toolGroupApp(item));
    await tester.pump();
    expect(find.byKey(const Key('tool_group_body_terminal-a')), findsOneWidget);
    expect(find.text('first output'), findsOneWidget);
    expect(find.text('second output'), findsNothing);
  });

  testWidgets('group follow disables away from bottom and restores on return', (
    tester,
  ) async {
    ConversationTimelineItem itemWith(int count) => projectConversationTimeline([
      for (var index = 0; index < count; index++)
        _tool(
          'terminal-$index',
          'shell_execute',
          output: List.generate(
            50,
            (line) => 'tool $index line $line',
          ).join('\n'),
        ),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(itemWith(20)));
    await tester.tap(find.byKey(const Key('tool_group_header_terminal-0')));
    await tester.pumpAndSettle();

    SingleChildScrollView scrollView() => tester.widget(
      find.byKey(const Key('tool_group_scroll_terminal-0')),
    );

    final scrollFinder = find.byKey(
      const Key('tool_group_scroll_terminal-0'),
    );
    final controller = scrollView().controller!;
    final notificationContext = scrollFinder.evaluate().single;
    UserScrollNotification(
      metrics: controller.position,
      context: notificationContext,
      direction: ScrollDirection.forward,
    ).dispatch(notificationContext);
    controller.jumpTo(controller.position.maxScrollExtent / 2);
    ScrollEndNotification(
      metrics: controller.position,
      context: notificationContext,
    ).dispatch(notificationContext);
    await tester.pump();
    final manualOffset = controller.offset;
    expect(manualOffset, lessThan(controller.position.maxScrollExtent));

    await tester.pumpWidget(_toolGroupApp(itemWith(21)));
    await tester.pumpAndSettle();
    expect(
      scrollView().controller!.offset,
      moreOrLessEquals(manualOffset, epsilon: 1),
    );

    UserScrollNotification(
      metrics: controller.position,
      context: notificationContext,
      direction: ScrollDirection.reverse,
    ).dispatch(notificationContext);
    controller.jumpTo(controller.position.maxScrollExtent);
    ScrollEndNotification(
      metrics: controller.position,
      context: notificationContext,
    ).dispatch(notificationContext);
    await tester.pump();
    expect(
      controller.offset,
      moreOrLessEquals(controller.position.maxScrollExtent, epsilon: 1),
    );

    await tester.pumpWidget(_toolGroupApp(itemWith(22)));
    await tester.pumpAndSettle();
    expect(
      scrollView().controller!.offset,
      moreOrLessEquals(
        scrollView().controller!.position.maxScrollExtent,
        epsilon: 1,
      ),
    );
  });

  testWidgets('terminal header reflects running and completed status', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        EventTile(
          event: _tool(
            'terminal-running',
            'shell_execute',
            status: EventStatus.running,
            input: const {'command': 'pwd'},
          ),
        ),
      ),
    );

    expect(find.text('Running: pwd', findRichText: true), findsOneWidget);
    expect(find.text('Ran: pwd', findRichText: true), findsNothing);

    await tester.pumpWidget(
      _app(
        EventTile(
          event: _tool(
            'terminal-done',
            'shell_execute',
            input: const {'command': 'pwd'},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Running: pwd', findRichText: true), findsNothing);
    expect(find.text('Ran: pwd', findRichText: true), findsOneWidget);
  });

  testWidgets('cancelled tool shows terminal state without a spinner', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app(
        EventTile(
          event: _tool(
            'search-cancelled',
            'web_search',
            status: EventStatus.cancelled,
            input: const {'query': 'Sanad'},
            output: 'Command cancelled by user.',
          ),
        ),
      ),
    );

    expect(
      find.text('Cancelled: "Sanad"', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.byKey(const Key('tool_running_progress_indicator')),
      findsNothing,
    );
    expect(find.byIcon(Icons.cancel_outlined), findsOneWidget);
  });

  testWidgets('modified file and line impact wrap as one unit', (
    tester,
  ) async {
    final item = projectConversationTimeline([
      _tool(
        'read-1',
        'file_read',
        input: const {'path': 'lib/a.dart'},
      ),
      _tool(
        'edit-1',
        'file_edit',
        input: const {
          'path': 'lib/b.dart',
          'old_string': 'old',
          'new_string': 'new',
        },
      ),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(item, width: 360));
    await tester.pumpAndSettle();

    final exploreTop = tester.getTopLeft(find.text('1 file explore')).dy;
    final modifiedTop = tester.getTopLeft(find.text('1 file modified')).dy;
    final addedTop = tester.getTopLeft(find.text('+1')).dy;
    final removedTop = tester.getTopLeft(find.text('-1')).dy;

    expect(modifiedTop, greaterThan(exploreTop));
    expect(addedTop, modifiedTop);
    expect(removedTop, modifiedTop);
  });

  testWidgets('group title animates cached file and line metrics', (
    tester,
  ) async {
    final firstItem = projectConversationTimeline([
      _tool(
        'read-1',
        'file_read',
        input: const {'path': 'lib/a.dart'},
      ),
      _tool(
        'edit-1',
        'file_edit',
        input: const {
          'path': 'lib/b.dart',
          'old_string': 'old',
          'new_string': 'new',
        },
      ),
    ]).single;

    await tester.pumpWidget(_toolGroupApp(firstItem));
    await tester.pumpAndSettle();
    expect(find.text('1 file explore'), findsOneWidget);
    expect(find.text('1 file modified'), findsOneWidget);
    expect(find.textContaining('Tool uses:'), findsNothing);
    expect(find.text('+1'), findsOneWidget);
    expect(find.text('-1'), findsOneWidget);
    expect(
      tester.widget<Text>(find.text('+1')).style?.fontWeight,
      FontWeight.normal,
    );
    expect(
      tester.widget<Text>(find.text('-1')).style?.fontWeight,
      FontWeight.normal,
    );

    final updatedItem = projectConversationTimeline([
      ...firstItem.events,
      _tool(
        'edit-2',
        'file_edit',
        input: const {
          'path': 'lib/b.dart',
          'old_string': 'one\ntwo',
          'new_string': 'one\ntwo\nthree',
        },
      ),
    ]).single;
    await tester.pumpWidget(_toolGroupApp(updatedItem));
    await tester.pump(const Duration(milliseconds: 10));

    expect(find.text('+4'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.text('+4'), findsOneWidget);
    expect(find.text('-3'), findsOneWidget);
    expect(find.text('1 file modified'), findsOneWidget);
  });

  testWidgets('group header labels follow the locale and count while English stays unchanged', (tester) async {
    CanonicalEvent eventFor(String kind, int index) => switch (kind) {
      'terminal run' => _tool('terminal-$index', 'shell_execute', input: {'command': 'echo $index'}, output: 'done'),
      'file search' => _tool('search-$index', 'search_glob', input: {'pattern': 'x$index'}, output: 'lib/a.dart'),
      'file explore' => _tool(
        'read-$index',
        'file_read',
        input: {'path': 'lib/a$index.dart'},
        output: jsonEncode({'type': 'text', 'file': {'content': 'x'}}),
      ),
      'file modified' => _tool(
        'edit-$index',
        'file_edit',
        input: {'path': 'lib/a$index.dart', 'old_string': 'old', 'new_string': 'new'},
        output: '',
      ),
      'web search' => _tool('web-search-$index', 'web_search', input: {'query': 'q$index'}, output: 'done'),
      'web fetch' => _tool('web-fetch-$index', 'web_fetch', input: {'url': 'https://example.invalid/$index'}, output: 'done'),
      'skill load' => _tool('skill-$index', 'skill_load', input: {'name': 'skill-$index'}, output: 'done'),
      'view image' => _tool('view-$index', 'view_image', input: {'path': 'img$index.png'}, output: 'done'),
      'memory' => _tool('memory-$index', 'memory', input: {'action': 'read'}, output: 'done'),
      'capability search' => _tool('caps-$index', 'tool_search', input: {'query': 'q$index'}, output: 'done'),
      _ => throw StateError(kind),
    };
    final filler = _tool('filler', 'schedule_task', input: {'action': 'create'}, output: 'done');
    final cases = <({String kind, Map<int, String> en, Map<int, String> ar})>[
      (kind: 'terminal run', en: {1: 'terminal run', 2: 'terminal runs', 11: 'terminal runs'}, ar: {1: 'أمر طرفية', 2: 'أوامر طرفية', 11: 'أمر طرفية'}),
      (kind: 'file search', en: {1: 'file search', 2: 'file searches', 11: 'file searches'}, ar: {1: 'بحث في الملفات', 2: 'بحث في الملفات', 11: 'بحث في الملفات'}),
      (kind: 'file explore', en: {1: 'file explore', 2: 'file explores', 11: 'file explores'}, ar: {1: 'قراءة ملف', 2: 'قراءات ملفات', 11: 'قراءة ملف'}),
      (kind: 'file modified', en: {1: 'file modified', 2: 'files modified', 11: 'files modified'}, ar: {1: 'ملف معدّل', 2: 'ملفات معدّلة', 11: 'ملفًا معدّلًا'}),
      (kind: 'web search', en: {1: 'web search', 2: 'web searches', 11: 'web searches'}, ar: {1: 'بحث في الويب', 2: 'بحث في الويب', 11: 'بحث في الويب'}),
      (kind: 'web fetch', en: {1: 'web fetch', 2: 'web fetches', 11: 'web fetches'}, ar: {1: 'صفحة ويب', 2: 'صفحات ويب', 11: 'صفحة ويب'}),
      (kind: 'skill load', en: {1: 'skill load', 2: 'skill loads', 11: 'skill loads'}, ar: {1: 'مهارة', 2: 'مهارات', 11: 'مهارة'}),
      (kind: 'view image', en: {1: 'view image', 2: 'view images', 11: 'view images'}, ar: {1: 'عرض صورة', 2: 'عرض صور', 11: 'عرض صورة'}),
      (kind: 'memory', en: {1: 'memory', 2: 'memories', 11: 'memories'}, ar: {1: 'استخدام للذاكرة', 2: 'استخدام للذاكرة', 11: 'استخدام للذاكرة'}),
      (kind: 'capability search', en: {1: 'capability search', 2: 'capability searches', 11: 'capability searches'}, ar: {1: 'بحث عن إمكانيات', 2: 'بحث عن إمكانيات', 11: 'بحث عن إمكانيات'}),
    ];

    for (final locale in const [Locale('en'), Locale('ar')]) {
      for (final scenario in cases) {
        for (final count in [1, 2, 3, 10, 11, if (scenario.kind == 'terminal run') 103]) {
          final events = <CanonicalEvent>[
            for (var index = 0; index < count; index++) eventFor(scenario.kind, index),
          ];
          if (events.length < 2) events.add(filler);
          final item = projectConversationTimeline(events).single;
          await tester.pumpWidget(_toolGroupApp(item, locale: locale));
          await tester.pumpAndSettle();
          final band = count == 1 ? 1 : (count <= 10 ? 2 : 11);
          final label = locale.languageCode == 'ar' ? scenario.ar[band]! : scenario.en[band]!;
          expect(
            find.text('$count $label'),
            findsOneWidget,
            reason: '$count ${scenario.kind} in ${locale.languageCode}',
          );
        }
      }
    }
  });

  test('view-image metadata maps identically from live and history', () {
    final media = _mediaJson('a');
    final mapper = UnifiedDeviceMapper();
    final live = mapper.mapLiveEvent({
      'event': 'tool_result',
      'payload': {
        'session_id': 'session-1',
        'tool_call_id': 'call-1',
        'tool': 'view_image',
        'output': 'Image Size: 1x1.',
        'media': media,
      },
    });
    final history = mapper.mapHistory([
      {
        'type': 'tool_result',
        'session_id': 'session-1',
        'tool_call_id': 'call-1',
        'tool': 'view_image',
        'output': 'Image Size: 1x1.',
        'media': media,
      },
    ]).single;

    expect(live?.viewImageMedia?.mediaId, history.viewImageMedia?.mediaId);
    expect(live?.viewImageMedia?.name, 'view-image.png');
  });

  testWidgets('view-image manual collapse survives a rebuild', (tester) async {
    final loader = _FakeMediaLoader.completed(_onePixelPng);
    Widget fixture() => _app(
      EventTile(
        key: const ValueKey('manual-view-image'),
        event: _viewImageEvent(),
        viewImageMediaLoader: loader,
      ),
    );
    await tester.pumpWidget(fixture());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_thumbnail')), findsOneWidget);
    await tester.tap(find.textContaining('View Image', findRichText: true));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_thumbnail')), findsNothing);
    await tester.pumpWidget(fixture());
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_thumbnail')), findsNothing);
  });

  testWidgets('a single viewed picture without a group keeps its standalone card', (tester) async {
    final loader = _FakeMediaLoader.completed(_onePixelPng);
    final item = projectConversationTimeline([_viewImageEvent()]).single;
    expect(item.isToolGroup, isFalse);

    await tester.pumpWidget(
      _app(EventTile(event: item.event, viewImageMediaLoader: loader)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(ToolGroupTile), findsNothing);
    expect(find.byKey(const Key('view_image_thumbnail')), findsOneWidget);
    expect(find.byKey(const Key('tool_group_thumbnail_tool_view_image')), findsNothing);
    await tester.tap(find.byKey(const Key('view_image_thumbnail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_lightbox')), findsOneWidget);
  });

  testWidgets('view-image thumbnail opens an accessible lightbox', (tester) async {
    final loader = _FakeMediaLoader.completed(_onePixelPng);
    await tester.pumpWidget(
      _app(
        EventTile(
          event: _viewImageEvent(),
          viewImageMediaLoader: loader,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('View Image', findRichText: true), findsOneWidget);
    expect(find.byKey(const Key('view_image_thumbnail')), findsOneWidget);
    await tester.tap(find.byKey(const Key('view_image_thumbnail')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_lightbox')), findsOneWidget);
    expect(find.byTooltip('Close image preview'), findsOneWidget);
    await tester.tap(find.byKey(const Key('view_image_lightbox_close')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('view_image_lightbox')), findsNothing);
  });

  testWidgets('view-image shows unavailable state and cancels hydration on disposal', (tester) async {
    final unavailable = _viewImageEvent(availability: 'unavailable');
    await tester.pumpWidget(
      _app(EventTile(event: unavailable, isExpanded: true)),
    );
    expect(find.byKey(const Key('view_image_no_longer_available')), findsOneWidget);

    final loader = _FakeMediaLoader.pending();
    await tester.pumpWidget(
      _app(
        EventTile(
          event: _viewImageEvent(),
          isExpanded: true,
          viewImageMediaLoader: loader,
        ),
      ),
    );
    expect(find.byKey(const Key('view_image_loading')), findsOneWidget);
    await tester.pumpWidget(
      const MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: SizedBox(),
      ),
    );
    expect(loader.cancelled, isTrue);
  });

  testWidgets('view-image typed text-only failure renders explanation and target filename without media or assistant text', (
    tester,
  ) async {
    final mapper = UnifiedDeviceMapper();
    final toolUse = mapper.mapLiveEvent({
      'event': 'tool_use',
      'payload': {
        'tool': 'view_image',
        'tool_call_id': 'call_view_unsupported_1',
        'input': {'path': '/workspace/test_chart.png', 'detail': 'auto'},
        'status': 'running',
      },
    })!;

    final toolResult = mapper.mapLiveEvent({
      'event': 'tool_result',
      'payload': {
        'tool': 'view_image',
        'tool_call_id': 'call_view_unsupported_1',
        'output': 'Image inspection is not supported because the active model route does not support image input.',
        'isError': true,
        'status': 'error',
        'toolResult': {
          'schemaVersion': 1,
          'blocks': [
            {
              'type': 'text',
              'text': 'Image inspection is not supported because the active model route does not support image input.',
            }
          ],
          'isError': true,
          'errorCode': 'execution_failed',
        },
      },
    })!;

    final merged = toolUse.merge(toolResult);

    await tester.pumpWidget(
      _app(EventTile(event: merged, isExpanded: true)),
    );

    expect(
      find.text('View Image: test_chart.png', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Image inspection is not supported because the active model route does not support image input.'),
      findsOneWidget,
    );
    expect(find.byIcon(Icons.error_outline_rounded), findsWidgets);
    expect(find.byKey(const Key('view_image_thumbnail')), findsNothing);
    expect(find.byKey(const Key('view_image_unavailable')), findsNothing);
  });

  testWidgets('view-image typed failure for unknown capability displays truthful guidance', (
    tester,
  ) async {
    final mapper = UnifiedDeviceMapper();
    final toolUse = mapper.mapLiveEvent({
      'event': 'tool_use',
      'payload': {
        'tool': 'view_image',
        'tool_call_id': 'call_view_unknown_1',
        'input': {'path': 'relative/sub/schema.png', 'detail': 'auto'},
        'status': 'running',
      },
    })!;

    final toolResult = mapper.mapLiveEvent({
      'event': 'tool_result',
      'payload': {
        'tool': 'view_image',
        'tool_call_id': 'call_view_unknown_1',
        'output': 'Image inspection is unavailable because image input capability is unknown for the active model route. Specify supports_image_input in config.yaml under model_capabilities.',
        'isError': true,
        'status': 'error',
      },
    })!;

    final merged = toolUse.merge(toolResult);

    await tester.pumpWidget(
      _app(EventTile(event: merged, isExpanded: true)),
    );

    expect(
      find.text('View Image: schema.png', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Image inspection is unavailable because image input capability is unknown for the active model route. Specify supports_image_input in config.yaml under model_capabilities.'),
      findsOneWidget,
    );
  });

  testWidgets('view-image ordinary file error remains honestly visible', (
    tester,
  ) async {
    final mapper = UnifiedDeviceMapper();
    final event = mapper.mapLiveEvent({
      'event': 'tool_result',
      'payload': {
        'tool': 'view_image',
        'tool_call_id': 'call_view_not_found',
        'input': {'path': 'missing_file.png'},
        'output': 'Image file was not found.',
        'isError': true,
        'status': 'error',
      },
    })!;

    await tester.pumpWidget(
      _app(EventTile(event: event, isExpanded: true)),
    );

    expect(
      find.text('View Image: missing_file.png', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Image file was not found.'),
      findsOneWidget,
    );
  });

  testWidgets('view-image history hydration parity with live event source', (
    tester,
  ) async {
    final mapper = UnifiedDeviceMapper();
    final history = mapper.mapHistory([
      {
        'id': 'msg-1',
        'type': 'tool_use',
        'tool': 'view_image',
        'input': {'path': 'hydrated.png'},
        'tool_call_id': 'call_hist_1',
      },
      {
        'id': 'msg-2',
        'type': 'tool_result',
        'tool': 'view_image',
        'output': 'Image inspection is not supported because the active model route does not support image input.',
        'isError': true,
        'status': 'error',
        'tool_call_id': 'call_hist_1',
      },
    ]);

    expect(history.length, 2);
    final merged = history[0].merge(history[1]);

    await tester.pumpWidget(
      _app(EventTile(event: merged, isExpanded: true)),
    );

    expect(
      find.text('View Image: hydrated.png', findRichText: true),
      findsOneWidget,
    );
    expect(
      find.textContaining('Image inspection is not supported because the active model route does not support image input.'),
      findsOneWidget,
    );
  });

  testWidgets('view-image running state without media renders executing progress and no failure banner', (
    tester,
  ) async {
    final runningEvent = CanonicalEvent(
      id: 'tool_running_1',
      kind: EventKind.toolCall,
      status: EventStatus.running,
      tool: {
        'name': 'view_image',
        'input': {'path': 'pending_chart.png'},
      },
      timestamp: DateTime.now(),
    );

    await tester.pumpWidget(
      _app(EventTile(event: runningEvent, isExpanded: true)),
    );

    expect(find.byKey(const Key('view_image_error')), findsNothing);
    expect(find.byKey(const Key('view_image_error_message')), findsNothing);
    expect(find.text('Executing tool...'), findsOneWidget);
    expect(find.textContaining('Failed'), findsNothing);
  });

  testWidgets('successful view_image with absent or ambiguous metadata is neutral and does not expose base64', (
    tester,
  ) async {
    const rawBase64 = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==';
    final ambiguousEvent = CanonicalEvent(
      id: 'tool_success_no_media',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      tool: {
        'name': 'view_image',
        'input': {'path': 'photo.png'},
        'output': {'type': 'image', 'data': rawBase64},
        'isError': false,
      },
      timestamp: DateTime.now(),
    );

    await tester.pumpWidget(
      _app(EventTile(event: ambiguousEvent, isExpanded: true)),
    );

    expect(find.byKey(const Key('view_image_error')), findsNothing);
    expect(find.byKey(const Key('view_image_error_message')), findsNothing);
    expect(find.byKey(const Key('view_image_unavailable')), findsOneWidget);
    expect(find.text('Image unavailable'), findsOneWidget);
    expect(find.textContaining('Failed'), findsNothing);
    expect(find.textContaining(rawBase64), findsNothing);
  });

  test('view-image repository scopes requests and evicts its bounded cache', () async {
    var requests = 0;
    final repository = ViewImageMediaRepository(
      baseUrl: 'http://127.0.0.1:58184',
      hardwareId: 'hardware-1',
      headerProvider: () async => {'x-sanad-local-token': 'test-token'},
      cache: ConversationMediaByteCache(maximumBytes: _onePixelPng.length),
      clientFactory: () => MockClient((request) async {
        requests++;
        expect(request.headers['x-sanad-local-token'], 'test-token');
        expect(request.url.queryParameters['session_id'], 'session-1');
        expect(request.url.queryParameters['device_id'], 'hardware-1');
        return http.Response.bytes(
          _onePixelPng,
          200,
          headers: {'content-type': 'image/png'},
        );
      }),
    );
    final first = ViewImageMedia.fromJson(_mediaJson('a'))!;
    final second = ViewImageMedia.fromJson(_mediaJson('b'))!;

    await repository.load(media: first, sessionId: 'session-1').bytes;
    await repository.load(media: first, sessionId: 'session-1').bytes;
    await repository.load(media: second, sessionId: 'session-1').bytes;
    await repository.load(media: first, sessionId: 'session-1').bytes;
    expect(requests, 3);
  });
}

Widget _app(Widget child, {double width = 800, Locale locale = const Locale('en')}) => MaterialApp(
  locale: locale,
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: Scaffold(
    body: SizedBox(width: width, height: 700, child: child),
  ),
);
Widget _toolGroupApp(
  ConversationTimelineItem item, {
  double width = 800,
  ValueChanged<String>? onOpenFile,
  Locale locale = const Locale('en'),
}) =>
    RightPanelOpenIntent(
      openFile: onOpenFile,
      child: _app(_ToolGroupHarness(item: item), width: width, locale: locale),
    );

class _ToolGroupHarness extends StatefulWidget {
  const _ToolGroupHarness({required this.item});

  final ConversationTimelineItem item;

  @override
  State<_ToolGroupHarness> createState() => _ToolGroupHarnessState();
}

class _ToolGroupHarnessState extends State<_ToolGroupHarness> {
  bool _isExpanded = false;
  final Set<String> _expandedChildren = {};

  @override
  Widget build(BuildContext context) {
    return ToolGroupTile(
      item: widget.item,
      isExpanded: _isExpanded,
      onToggleExpanded: (expanded) => setState(() => _isExpanded = expanded),
      expandedChildEventIds: _expandedChildren,
      onChildToggleExpanded: (eventId, expanded) {
        if (expanded) {
          _expandedChildren.add(eventId);
        } else {
          _expandedChildren.remove(eventId);
        }
      },
    );
  }
}

CanonicalEvent _tool(
  String id,
  String name, {
  EventStatus status = EventStatus.done,
  Map<String, dynamic>? input,
  Object? output,
}) => CanonicalEvent(
  id: id,
  kind: EventKind.toolCall,
  status: status,
  tool: {
    'name': name,
    if (input != null) 'input': input,
    if (output != null) 'output': output,
  },
  timestamp: DateTime.utc(2026, 8, 14),
);

Map<String, dynamic> _mediaJson(String character, {String availability = 'available'}) => {
  'media_id': List.filled(64, character).join(),
  'name': 'view-image.png',
  'mime_type': 'image/png',
  'width': 1,
  'height': 1,
  'availability': availability,
};

CanonicalEvent _viewImageEvent({String availability = 'available'}) => CanonicalEvent(
  id: 'tool_view_image',
  kind: EventKind.toolCall,
  status: EventStatus.done,
  sessionId: 'session-1',
  tool: {
    'name': 'view_image',
    'output': 'Image Size: 1x1.',
    'media': _mediaJson('a', availability: availability),
  },
  timestamp: DateTime.utc(2026, 9, 15),
);

final Uint8List _onePixelPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

class _FakeMediaLoader implements ViewImageMediaLoader {
  _FakeMediaLoader.completed(Uint8List bytes) : _completer = Completer<Uint8List>()..complete(bytes);

  _FakeMediaLoader.pending() : _completer = Completer<Uint8List>();

  final Completer<Uint8List> _completer;
  bool cancelled = false;

  @override
  ViewImageMediaLoad load({
    required ViewImageMedia media,
    required String sessionId,
  }) => ViewImageMediaLoad(
    bytes: _completer.future,
    cancel: () => cancelled = true,
  );
}
