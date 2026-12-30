import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/data/mappers/unified_device_mapper.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/tool_row.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  final mapper = UnifiedDeviceMapper();
  const content = 'Remember the notes from the hook';
  const messageId = 'hook:test-1';
  const metadata = {
    'message_id': messageId,
    'origin_kind': 'hook',
    'hook_event': 'SessionStart',
    'hook_source': 'compact',
    'received_at': '2026-12-28T10:00:00.000Z',
  };

  CanonicalEvent hookEvent({
    String text = content,
    String eventName = 'SessionStart',
    String source = 'compact',
  }) => mapper.mapLiveEvent({
    'event': 'hook_output',
    'payload': {
      'session_id': 's1',
      'content': text,
      'timestamp': '2026-12-28T10:00:00.000Z',
      'message_id': messageId,
      'origin_kind': 'hook',
      'hook_event': eventName,
      'hook_source': source,
      'metadata': {
        ...metadata,
        'hook_event': eventName,
        'hook_source': source,
      },
    },
  })!;

  CanonicalEvent toolEvent({required String id, String toolCallId = 'call'}) => CanonicalEvent(
    id: id,
    kind: EventKind.toolCall,
    status: EventStatus.done,
    timestamp: DateTime.utc(2026, 12, 28, 10),
    toolCallId: toolCallId,
    tool: {
      'name': 'shell_execute',
      'input': {'command': 'echo finished'},
      'output': 'finished',
    },
    runtimeMs: 400,
  );

  Widget host(
    CanonicalEvent event, {
    Locale locale = const Locale('en'),
  }) => MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: SingleChildScrollView(child: EventTile(event: event)),
    ),
  );

  String hookTitle(WidgetTester tester) => tester
      .widgetList<RichText>(
        find.descendant(
          of: find.byType(ToolRowTitleText),
          matching: find.byType(RichText),
        ),
      )
      .map((rich) => rich.text.toPlainText())
      .join();

  test('live and reloaded hook entries share one collapsed canonical entry', () {
    final live = mapper.mapLiveEvent({
      'event': 'hook_output',
      'payload': {
        'session_id': 's1',
        'content': content,
        'timestamp': '2026-12-28T10:00:00.000Z',
        'message_id': messageId,
        'origin_kind': 'hook',
        'hook_event': 'SessionStart',
        'hook_source': 'compact',
        'metadata': metadata,
      },
    });
    final history = mapper.mapHistory([
      {
        'id': 'row-1',
        'event_id': 'row-1',
        'session_id': 's1',
        'type': 'hook_output',
        'content': content,
        'created_at': '2026-12-28T10:00:00.000Z',
        'message_id': messageId,
        'metadata': metadata,
      },
    ]).single;

    for (final event in [live!, history]) {
      expect(event.id, messageId);
      expect(event.kind, EventKind.informational);
      expect(event.status, EventStatus.done);
      expect(event.text, content);
      expect(event.isHookOutput, isTrue);
      expect(event.isBackgroundResult, isFalse);
      expect(event.hookEvent, 'SessionStart');
      expect(event.hookSource, 'compact');
    }
  });

  testWidgets('hook row matches a finished shell row height and uses its own icon', (
    tester,
  ) async {
    final hook = hookEvent();

    await tester.pumpWidget(host(hook));
    final hookHeight = tester.getSize(find.byType(EventTile)).height;
    await tester.pumpWidget(host(toolEvent(id: 'shell', toolCallId: 'call-shell')));
    final shellHeight = tester.getSize(find.byType(EventTile)).height;
    expect(hookHeight, shellHeight);

    await tester.pumpWidget(host(hook));
    final iconFinder = find.byIcon(Icons.phishing_rounded);
    expect(iconFinder, findsOneWidget);
    final icon = tester.widget<Icon>(iconFinder);
    expect(icon.icon, Icons.phishing_rounded);
    expect(icon.size, 18);
    expect(icon.color, Colors.grey.withValues(alpha: 0.7));
    expect(hookTitle(tester), 'Hook: SessionStart compact');
    expect(find.byType(ToolRowHeader), findsOneWidget);
    expect(find.byType(Divider), findsNothing);
    expect(find.byType(ToolRowRunningMark), findsNothing);
    expect(find.byType(ToolBackgroundMark), findsNothing);
    expect(find.byType(ToolRowActionButton), findsNothing);
    expect(find.byKey(const Key('tool_header_runtime')), findsNothing);
    expect(find.byKey(const Key('tool_header_timer')), findsNothing);
  });

  testWidgets('hook output opens and closes as a bounded selectable text box', (
    tester,
  ) async {
    final longContent = List.generate(
      80,
      (index) => 'line ${index + 1}: hook output',
    ).join('\n');
    await tester.pumpWidget(host(hookEvent(text: longContent)));
    final closedHeight = tester.getSize(find.byType(EventTile)).height;
    final toggle = find.byKey(const Key('hook-output-event-$messageId'));

    expect(find.text(longContent), findsNothing);
    expect(toggle, findsOneWidget);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(find.text(longContent), findsOneWidget);
    final box = find.byType(ToolRowExpandedBox);
    expect(box, findsOneWidget);
    expect(
      tester.getSize(box).width,
      tester.getSize(find.byType(ToolRowHeader)).width,
    );
    expect(
      find.descendant(of: box, matching: find.byType(SelectionArea)),
      findsOneWidget,
    );
    expect(
      find.descendant(of: box, matching: find.byType(SingleChildScrollView)),
      findsOneWidget,
    );
    expect(tester.getSize(box).height, lessThanOrEqualTo(540));
    expect(tester.getSize(find.byType(EventTile)).height, greaterThan(closedHeight));
    expect(tester.takeException(), isNull);

    await tester.tap(toggle);
    await tester.pumpAndSettle();

    expect(find.text(longContent), findsNothing);
    expect(box, findsNothing);
    expect(tester.getSize(find.byType(EventTile)).height, closedHeight);
  });

  testWidgets('hook row title is localized in Arabic', (tester) async {
    final ar = lookupAppLocalizations(const Locale('ar'));

    await tester.pumpWidget(host(hookEvent(), locale: const Locale('ar')));

    expect(hookTitle(tester), '${ar.hookTitlePrefix}SessionStart compact');
    expect(
      Directionality.of(tester.element(find.byType(ToolRowLayout))),
      TextDirection.rtl,
    );
  });

  testWidgets('a ContextThreshold hook_output still shows its own row', (
    tester,
  ) async {
    final event = hookEvent(eventName: 'ContextThreshold', source: '70');
    expect(event.isHookOutput, isTrue);
    expect(event.hookEvent, 'ContextThreshold');
    expect(event.hookSource, '70');

    await tester.pumpWidget(host(event));
    expect(find.byIcon(Icons.phishing_rounded), findsOneWidget);
    expect(hookTitle(tester), 'Hook: ContextThreshold 70');
    expect(find.text(content), findsNothing);
  });

  test('hook output stays its own row between consecutive tool groups', () {
    final items = projectConversationTimeline([
      toolEvent(id: 'tool-1', toolCallId: 'call-1'),
      toolEvent(id: 'tool-2', toolCallId: 'call-2'),
      hookEvent(),
      toolEvent(id: 'tool-3', toolCallId: 'call-3'),
      toolEvent(id: 'tool-4', toolCallId: 'call-4'),
    ]);

    expect(items, hasLength(3));
    expect(items[0].isToolGroup, isTrue);
    expect(items[0].events.map((event) => event.id), ['tool-1', 'tool-2']);
    expect(items[1].isToolGroup, isFalse);
    expect(items[1].event.isHookOutput, isTrue);
    expect(items[2].isToolGroup, isTrue);
    expect(items[2].events.map((event) => event.id), ['tool-3', 'tool-4']);
  });
}
