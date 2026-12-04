import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/canonical_event.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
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
