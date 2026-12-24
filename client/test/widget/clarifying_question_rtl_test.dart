import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/utils/conversation_timeline_projection.dart';
import 'package:sanad_client/features/conversations/presentation/utils/text_utils.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/clarifying_question_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/event_tile.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/tools/ask_user_tool_tile.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

void main() {
  test('detects Arabic extended Unicode blocks as RTL', () {
    expect(TextUtils.getTextDirection('\u0870'), TextDirection.rtl);
    expect(TextUtils.getTextDirection('\u08A0'), TextDirection.rtl);
  });

  test('uses the first strong English character even with later Arabic', () {
    expect(
      TextUtils.getTextDirection('This is an English sentence with "مرحبا".'),
      TextDirection.ltr,
    );
  });

  test('uses the first strong Arabic character even when English is the majority', () {
    expect(
      TextUtils.getTextDirection('مرحبا this sentence continues mostly in English for a long time.'),
      TextDirection.rtl,
    );
  });

  test('detects RTL for Arabic sentence containing a long English URL', () {
    expect(
      TextUtils.getTextDirection(
        'يرجى زيارة الرابط التالي: https://github.com/flutter/flutter/issues/very/long/url/path',
      ),
      TextDirection.rtl,
    );
  });

  test('ignores neutral Markdown and numbers before the first strong character', () {
    expect(TextUtils.getTextDirection('1. # هذا title continues in English'), TextDirection.rtl);
    expect(TextUtils.getTextDirection('- [ ] مهمة الجديدة remains pending'), TextDirection.rtl);
    expect(TextUtils.getTextDirection('> 42... English ثم العربية'), TextDirection.ltr);
  });

  test('detects multi-line text direction based on first strong directional line', () {
    const arabicFirst = 'مرحبا بك في المساعد الذكي\n```bash\ngit status\n```';
    expect(TextUtils.getTextDirection(arabicFirst), TextDirection.rtl);

    const englishFirst = 'Here is the command output:\nنجحت العملية بالكامل';
    expect(TextUtils.getTextDirection(englishFirst), TextDirection.ltr);
  });

  test('resolves to RTL when multi-line response is predominantly Arabic despite English intro', () {
    const mixedAssistantMessage = 'Note:\nمرحبا بك في المساعد الذكي.\nتم إنجاز كافة المهام بنجاح وبدقة عالية وفق الشروط المحددة.';
    expect(TextUtils.getTextDirection(mixedAssistantMessage), TextDirection.rtl);
  });

  test('resolves to RTL for single-line text starting with English tag or commit like 99x', () {
    const taggedArabic = '99x مسح نظيف — لا شيء فُقد (الفرع كان عند الأساس، لا commits جديدة)';
    expect(TextUtils.getTextDirection(taggedArabic), TextDirection.rtl);
  });

  test('defaults to LTR for empty, whitespace, and neutral punctuation/numbers', () {
    expect(TextUtils.getTextDirection(null), TextDirection.ltr);
    expect(TextUtils.getTextDirection(''), TextDirection.ltr);
    expect(TextUtils.getTextDirection('   '), TextDirection.ltr);
    expect(TextUtils.getTextDirection('12345!@#\$%^&*()'), TextDirection.ltr);
  });

  testWidgets('completed ask_user omits the generic event header', (tester) async {
    final event = CanonicalEvent(
      id: 'event-header-rtl',
      kind: EventKind.toolCall,
      timestamp: DateTime(2026),
      tool: {
        'name': 'system_ask_user',
        'input': {
          'questions': [
            {'question': 'ما هو استفسارك؟'},
          ],
        },
        'output': jsonEncode([
          {'question': 'ما هو استفسارك؟', 'answer': 'هذه إجابتي'},
        ]),
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EventTile(event: event),
        ),
      ),
    );

    expect(find.byType(InkWell), findsNothing);
    expect(find.textContaining('Ask'), findsNothing);
    _expectDirection(
      tester,
      'ما هو استفسارك؟',
      TextDirection.rtl,
      TextAlign.right,
    );
    _expectDirection(
      tester,
      'هذه إجابتي',
      TextDirection.rtl,
      TextAlign.right,
    );
  });

  testWidgets('resolves every clarifying question string direction independently', (tester) async {
    await _pumpClarifyingCard(
      tester,
      const DeviceSuspendedRequest(
        requestId: 'request-1',
        sessionId: 'session-1',
        toolName: 'system_ask_user',
        permissionClass: 'clarification',
        scope: 'session',
        workspaceId: null,
        workspaceName: null,
        workspacePath: null,
        toolInput: {
          'questions': [
            {
              'question': 'ما الوضع الذي تفضله؟',
              'options': ['سريع', 'Safe'],
            },
          ],
        },
        tool: {'name': 'system_ask_user'},
      ),
    );

    _expectDirection(tester, 'ما الوضع الذي تفضله؟', TextDirection.rtl, TextAlign.right);
    _expectDirection(tester, '1  سريع', TextDirection.rtl, TextAlign.right);
    _expectDirection(tester, '2  Safe', TextDirection.ltr, TextAlign.left);
  });

  testWidgets('switches custom answer input direction while typing Arabic', (tester) async {
    await _pumpClarifyingCard(
      tester,
      const DeviceSuspendedRequest(
        requestId: 'request-2',
        sessionId: 'session-1',
        toolName: 'system_ask_user',
        permissionClass: 'clarification',
        scope: 'session',
        workspaceId: null,
        workspaceName: null,
        workspacePath: null,
        toolInput: {
          'questions': [
            {
              'question': 'اكتب إجابتك',
              'options': <String>[],
            },
          ],
        },
        tool: {'name': 'system_ask_user'},
      ),
    );

    await tester.enterText(find.byKey(const Key('clarifying_question_input')), 'هذه إجابتي');
    await tester.pump();

    final input = tester.widget<TextField>(find.byKey(const Key('clarifying_question_input')));
    expect(input.textDirection, TextDirection.rtl);
    expect(input.textAlign, TextAlign.right);
  });

  testWidgets('renders completed Arabic questions and answers as RTL', (tester) async {
    final event = CanonicalEvent(
      id: 'event-1',
      kind: EventKind.toolCall,
      timestamp: DateTime(2026),
      tool: {
        'name': 'system_ask_user',
        'output': jsonEncode([
          {
            'question': 'ما اللون المفضل؟',
            'answer': 'الأزرق',
          },
        ]),
      },
    );

    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: AskUserToolTile(event: event),
        ),
      ),
    );

    _expectDirection(tester, 'ما اللون المفضل؟', TextDirection.rtl, TextAlign.right);
    _expectDirection(tester, 'الأزرق', TextDirection.rtl, TextAlign.right);

    final rows = tester.widgetList<Row>(find.byType(Row));
    expect(rows.length, 2);
    expect(rows.first.textDirection, TextDirection.rtl);
    expect(rows.last.textDirection, TextDirection.rtl);
  });

  testWidgets('renders a CLI-origin plain-text answer as question and answer', (
    tester,
  ) async {
    // The production pipeline always ships the tool input JSON-encoded, while a
    // CLI producer recorded this answer as plain text. The tile must resolve the
    // question from the encoded arguments instead of printing them.
    await _pumpCompletedTile(
      tester,
      input: jsonEncode({
        'questions': [
          {
            'question': 'Which database dialect should we target?',
            'options': ['PostgreSQL', 'SQLite'],
          },
        ],
      }),
      output: 'PostgreSQL',
    );

    expect(find.textContaining('{"questions"'), findsNothing);
    expect(find.textContaining('"options"'), findsNothing);
    expect(find.text('Which database dialect should we target?'), findsOneWidget);
    expect(find.text('PostgreSQL'), findsOneWidget);
    expect(find.text('Question:'), findsOneWidget);
    expect(find.text('User Answer:'), findsOneWidget);
  });

  testWidgets('renders a JSON-object answer as question and answer', (
    tester,
  ) async {
    await _pumpCompletedTile(
      tester,
      input: jsonEncode({
        'questions': [
          {'question': 'Which database dialect should we target?'},
        ],
      }),
      output: jsonEncode({'answer': 'MySQL 8.0'}),
    );

    expect(find.textContaining('{"answer"'), findsNothing);
    expect(find.text('Which database dialect should we target?'), findsOneWidget);
    expect(find.text('MySQL 8.0'), findsOneWidget);
    expect(find.text('Question:'), findsOneWidget);
    expect(find.text('User Answer:'), findsOneWidget);
  });

  testWidgets('reports a completed clarification without an answer', (
    tester,
  ) async {
    await _pumpCompletedTile(
      tester,
      input: jsonEncode({
        'questions': [
          {'question': 'Which database dialect should we target?'},
        ],
      }),
    );

    expect(find.text('Which database dialect should we target?'), findsOneWidget);
    expect(find.text('No answer provided.'), findsOneWidget);
  });

  group('a moved clarification is presented from its background block', () {
    // The exact text the model reads on a move. It is data here: the tile must
    // never decide a state by matching it.
    const moveNotice =
        'Still running in the background as task task-1. The result will arrive '
        'in this conversation by itself. Do not wait, sleep or check for it. Go '
        'on with work that does not depend on it, or end your reply; you will '
        'continue when it arrives.';
    final questionInput = jsonEncode({
      'questions': [
        {'question': 'Which mode?'},
      ],
    });

    CanonicalEvent moved({
      String state = 'awaiting_user',
      String? output = moveNotice,
      String? input,
    }) => CanonicalEvent(
      id: 'event-moved',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      timestamp: DateTime(2026),
      toolCallId: 'call-1',
      metadata: {
        'background': {'state': state, 'task_id': 'task-1'},
      },
      tool: {
        'name': 'system_ask_user',
        if (input != null) 'input': input,
        if (output != null) 'output': output,
      },
    );

    testWidgets('waiting shows the question and the English waiting line', (
      tester,
    ) async {
      await _pumpTile(tester, moved(input: questionInput));

      expect(find.text('Which mode?'), findsOneWidget);
      expect(find.byKey(const Key('ask_user_waiting_for_answer')), findsOneWidget);
      expect(find.text('Waiting for your answer'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
      expect(find.text('User Answer:'), findsNothing);
    });

    testWidgets('waiting shows the question and the Arabic waiting line', (
      tester,
    ) async {
      await _pumpTile(tester, moved(input: questionInput), locale: const Locale('ar'));

      expect(find.text('Which mode?'), findsOneWidget);
      expect(find.text('بانتظار إجابتك'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
    });

    testWidgets('the answer replaces the waiting line in the same row live', (
      tester,
    ) async {
      await _pumpTile(tester, moved(input: questionInput));
      expect(find.text('Waiting for your answer'), findsOneWidget);

      await _pumpTile(
        tester,
        moved(
          state: 'done',
          input: questionInput,
          output: jsonEncode([
            {'question': 'Which mode?', 'answer': 'Fast'},
          ]),
        ),
      );

      expect(find.text('Fast'), findsOneWidget);
      expect(find.text('Which mode?'), findsOneWidget);
      expect(find.text('Waiting for your answer'), findsNothing);
      expect(find.textContaining('Still running in the background'), findsNothing);
    });

    testWidgets('an answered row reloaded from history shows the real answer', (
      tester,
    ) async {
      await _pumpTile(
        tester,
        moved(
          state: 'delivered',
          input: questionInput,
          output: jsonEncode([
            {'question': 'Which mode?', 'answer': 'Safe'},
          ]),
        ),
        locale: const Locale('ar'),
      );

      expect(find.text('Which mode?'), findsOneWidget);
      expect(find.text('Safe'), findsOneWidget);
      expect(find.text('بانتظار إجابتك'), findsNothing);
    });

    testWidgets('a still-running row never re-claims the wait or the notice', (
      tester,
    ) async {
      await _pumpTile(tester, moved(state: 'running', input: questionInput));

      expect(find.text('Running'), findsOneWidget);
      expect(find.text('Waiting for your answer'), findsNothing);
      expect(find.textContaining('Still running in the background'), findsNothing);
    });

    for (final (state, line) in [
      ('cancelled', 'Background task cancelled'),
      ('timedOut', 'Background task timed out'),
      ('interrupted', 'Background task interrupted'),
    ]) {
      testWidgets('a $state task says so', (tester) async {
        await _pumpTile(tester, moved(state: state, input: questionInput));

        expect(find.text(line), findsOneWidget);
        expect(find.text('Which mode?'), findsOneWidget);
        expect(find.textContaining('Still running in the background'), findsNothing);
      });
    }

    testWidgets('a finished moved row never shows the notice as the answer in English and Arabic', (tester) async {
      await _pumpTile(
        tester,
        moved(state: 'done', input: questionInput, output: moveNotice),
      );

      expect(find.text('Which mode?'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
      expect(find.text('User Answer:'), findsNothing);
      expect(find.text('Finished'), findsOneWidget);

      await _pumpTile(
        tester,
        moved(state: 'delivered', input: questionInput, output: moveNotice),
        locale: const Locale('ar'),
      );

      expect(find.textContaining('Still running in the background'), findsNothing);
      expect(find.text('انتهت'), findsOneWidget);
    });

    testWidgets('an old row without the block keeps a safe neutral line', (
      tester,
    ) async {      await _pumpTile(
        tester,
        CanonicalEvent(
          id: 'event-old',
          kind: EventKind.toolCall,
          status: EventStatus.done,
          timestamp: DateTime(2026),
          tool: {
            'name': 'system_ask_user',
            'input': questionInput,
          },
        ),
      );

      expect(find.text('Which mode?'), findsOneWidget);
      expect(find.text('No answer provided.'), findsOneWidget);
    });
  });

  group('an answered moved question shows its answer once from the paired result', () {
    const question = 'Which mode?';
    final questionInput = jsonEncode({
      'questions': [
        {'question': question},
      ],
    });
    const moveNotice =
        'Still running in the background as task task-1. The result will arrive '
        'in this conversation by itself.';

    CanonicalEvent moved({String state = 'done', String? output = moveNotice}) => CanonicalEvent(
      id: 'ask-moved',
      kind: EventKind.toolCall,
      status: EventStatus.done,
      timestamp: DateTime(2026),
      toolCallId: 'call-1',
      metadata: {
        'background': {'state': state, 'task_id': 'task-1'},
      },
      tool: {
        'name': 'system_ask_user',
        'input': questionInput,
        'output': output,
      },
    );

    CanonicalEvent result(String answer) => CanonicalEvent(
      id: 'background:task-1',
      kind: EventKind.informational,
      status: EventStatus.done,
      timestamp: DateTime(2026, 1, 1, 0, 1),
      text: 'Background task task-1 finished.\nTool: system_ask_user\nOutput:\n'
          '${jsonEncode([{'question': question, 'answer': answer}])}',
      metadata: const {
        'origin_kind': 'background_result',
        'background_task_id': 'task-1',
        'background_task_status': 'done',
      },
    );

    Future<void> pumpTimeline(WidgetTester tester, List<CanonicalEvent> events) async {
      final items = projectConversationTimeline(events);
      await tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: const [Locale('en'), Locale('ar')],
          home: Scaffold(
            body: Column(
              children: [
                for (final item in items)
                  EventTile(
                    key: ValueKey(item.id),
                    event: item.event,
                    backgroundResultOutput: item.backgroundResultOutput,
                  ),
              ],
            ),
          ),
        ),
      );
    }

    testWidgets('live: the second entry answer lands in the question row only once', (tester) async {
      await pumpTimeline(tester, [moved(), result('Fast')]);

      expect(find.text(question), findsOneWidget);
      expect(find.text('Fast'), findsOneWidget);
      expect(find.text('Finished'), findsNothing);
      expect(find.text('Waiting for your answer'), findsNothing);
      expect(find.textContaining('Still running in the background'), findsNothing);
      expect(find.byKey(const Key('background-result-event-task-1')), findsNothing);
    });

    testWidgets('restored: the reloaded pair shows the answer once', (tester) async {
      await pumpTimeline(tester, [
        moved(
          state: 'delivered',
          output: jsonEncode([
            {'question': question, 'answer': 'Safe'},
          ]),
        ),
        result('Safe'),
      ]);

      expect(find.text(question), findsOneWidget);
      expect(find.text('Safe'), findsOneWidget);
      expect(find.textContaining('Still running in the background'), findsNothing);
      expect(find.byKey(const Key('background-result-event-task-1')), findsNothing);
    });
  });
}

Future<void> _pumpCompletedTile(
  WidgetTester tester, {
  required String input,
  String? output,
}) async {
  final event = CanonicalEvent(
    id: 'event-completed-ask-user',
    kind: EventKind.toolCall,
    timestamp: DateTime(2026),
    tool: {
      'name': 'system_ask_user',
      'input': input,
      if (output != null) 'output': output,
    },
  );

  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en'), Locale('ar')],
      home: Scaffold(
        body: AskUserToolTile(event: event),
      ),
    ),
  );
}

Future<void> _pumpTile(
  WidgetTester tester,
  CanonicalEvent event, {
  Locale locale = const Locale('en'),
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: const [Locale('en'), Locale('ar')],
      home: Scaffold(
        body: AskUserToolTile(event: event),
      ),
    ),
  );
}

Future<void> _pumpClarifyingCard(
  WidgetTester tester,
  DeviceSuspendedRequest request,
) async {
  await tester.pumpWidget(
    MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ClarifyingQuestionCard(
          request: request,
          borderColor: Colors.blue,
        ),
      ),
    ),
  );
  await tester.pump();
}

void _expectDirection(
  WidgetTester tester,
  String text,
  TextDirection direction,
  TextAlign alignment,
) {
  final widget = tester.widget<Text>(find.text(text));
  expect(widget.textDirection, direction);
  expect(widget.textAlign, alignment);
}
