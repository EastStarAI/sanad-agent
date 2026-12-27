import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/composer_surface.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_permission_card.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/waiting_card_frame.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

class _RecordingInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _RecordingInputCubit() : super(const ConversationInputState());

  final List<String> approved = [];
  final List<String> denied = [];
  final List<Map<String, String>> answers = [];
  final List<String> skips = [];
  final List<Map<String, Object>> secrets = [];

  @override
  Future<void> approvePendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String scope,
  }) async {
    approved.add('${request.requestId}:$scope');
  }

  @override
  Future<bool> denyPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    String? comment,
  }) async {
    denied.add('${request.requestId}:${comment ?? ''}');
    return true;
  }

  @override
  Future<bool> skipAllClarifyingQuestions({
    required DeviceSuspendedRequest request,
  }) async {
    final payload = [
      for (final question in request.questions)
        {
          'question': question['question']?.toString() ?? '',
          'answer': 'user skipped this questions',
        },
    ];
    answers.add({'requestId': request.requestId, 'answer': jsonEncode(payload)});
    return true;
  }

  @override
  Future<void> answerPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
    required String answer,
  }) async {
    answers.add({'requestId': request.requestId, 'answer': answer});
  }

  @override
  Future<bool> skipPendingSuspendedRequest({
    required DeviceSuspendedRequest request,
  }) async {
    skips.add(request.requestId);
    return true;
  }

  @override
  Future<bool> submitSecretRequest({
    required DeviceSuspendedRequest request,
    required Map<String, String> values,
  }) async {
    secrets.add({'requestId': request.requestId, 'values': Map<String, String>.of(values)});
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DeviceSuspendedRequest _permission() => const DeviceSuspendedRequest(
  requestId: 'req-perm',
  sessionId: 'session-1',
  toolName: 'shell_execute',
  permissionClass: 'shell_execution',
  scope: 'once',
  workspaceId: null,
  workspaceName: null,
  workspacePath: null,
  toolInput: {'command': 'rm -rf build'},
  tool: {'name': 'shell_execute', 'display_name': 'shell_execute'},
);

DeviceSuspendedRequest _question({List<String> options = const ['Fast', 'Safe']}) => DeviceSuspendedRequest(
  requestId: 'req-q',
  sessionId: 'session-1',
  toolName: 'system_ask_user',
  permissionClass: 'clarification',
  scope: 'session',
  workspaceId: null,
  workspaceName: null,
  workspacePath: null,
  toolInput: {
    'questions': [
      {'question': 'Which mode?', 'options': options},
    ],
  },
  tool: const {'name': 'system_ask_user'},
);

DeviceSuspendedRequest _secret() => DeviceSuspendedRequest.fromJson({
  'request_id': 'req-secret',
  'session_id': 'session-1',
  'tool_name': DeviceSuspendedRequest.secretRequestToolName,
  'reason': 'Connect to the demo database',
  'fields': [
    {'name': 'TOKEN', 'label': 'API Token', 'masked': true, 'required': true},
  ],
});

const _phone = Size(390, 844);
const _desktop = Size(1280, 900);

Future<void> _pump(
  WidgetTester tester,
  _RecordingInputCubit cubit,
  DeviceSuspendedRequest request, {
  required Size size,
  required Locale locale,
  double textScale = 1.0,
}) async {
  tester.view.devicePixelRatio = 1.0;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final cardWidth = size.width >= 1000 ? 760.0 : size.width - 32;
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: BlocProvider<ConversationInputCubit>.value(
          value: cubit,
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Center(
              child: SizedBox(
                width: cardWidth,
                child: ConversationPermissionCard(request: request, borderColor: Colors.grey),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

typedef _ActionCenter = ({String name, Offset center});

List<String> _readingOrder(
  WidgetTester tester,
  Map<String, Key> items,
  TextDirection direction,
) {
  final entries = <_ActionCenter>[
    for (final entry in items.entries) (name: entry.key, center: tester.getCenter(find.byKey(entry.value))),
  ]..sort((a, b) => a.center.dy.compareTo(b.center.dy));
  final rows = <List<_ActionCenter>>[];
  for (final entry in entries) {
    if (rows.isEmpty || (entry.center.dy - rows.last.first.center.dy).abs() >= 8) {
      rows.add([entry]);
    } else {
      rows.last.add(entry);
    }
  }
  return [
    for (final row in rows)
      ...(row..sort(
            (a, b) => direction == TextDirection.ltr
                ? a.center.dx.compareTo(b.center.dx)
                : b.center.dx.compareTo(a.center.dx),
          ))
          .map((entry) => entry.name),
  ];
}

void _expectSharedFrame(WidgetTester tester) {
  final frame = tester.widget<WaitingCardFrame>(find.byType(WaitingCardFrame));
  expect(frame.translucent, isTrue);
  final surface = tester.widget<ComposerSurface>(find.byType(ComposerSurface));
  expect(surface.blur, isFalse);
  expect(tester.takeException(), isNull);
}

void main() {
  final matrix = <(String, Size)>[('phone', _phone), ('desktop', _desktop)];
  const locales = [Locale('en'), Locale('ar')];

  for (final locale in locales) {
    final isRtl = locale.languageCode == 'ar';
    final direction = isRtl ? TextDirection.rtl : TextDirection.ltr;
    final l10n = lookupAppLocalizations(locale);
    for (final (sizeName, size) in matrix) {
      testWidgets('permission card layout and action order ${locale.languageCode} $sizeName', (tester) async {
        final cubit = _RecordingInputCubit();
        addTearDown(cubit.close);
        await _pump(tester, cubit, _permission(), size: size, locale: locale);

        _expectSharedFrame(tester);
        expect(find.text(l10n.allowShellExecuteTitle), findsOneWidget);
        expect(find.text(l10n.permissionDeny), findsOneWidget);
        expect(find.text(l10n.permissionAlwaysAllow), findsOneWidget);
        expect(find.text(l10n.permissionAllowOnce), findsOneWidget);
        expect(
          _readingOrder(
            tester,
            const {
              'deny': ValueKey('permission_option_deny'),
              'always': ValueKey('permission_option_always'),
              'once': ValueKey('permission_option_once'),
            },
            direction,
          ),
          ['deny', 'always', 'once'],
        );
        expect(
          tester.widget<WaitingCardActionButton>(find.byKey(const ValueKey('permission_option_once'))).emphasised,
          isTrue,
        );
        expect(
          tester.widget<WaitingCardActionButton>(find.byKey(const ValueKey('permission_option_deny'))).emphasised,
          isFalse,
        );
        expect(find.byKey(const ValueKey('permission_deny_comment_input')), findsNothing);
        expect(find.byKey(const ValueKey('permission_deny_submit_button')), findsNothing);
      });

      testWidgets('permission always-allow menu scopes ${locale.languageCode} $sizeName', (tester) async {
        final cubit = _RecordingInputCubit();
        addTearDown(cubit.close);
        await _pump(tester, cubit, _permission(), size: size, locale: locale);

        expect(find.text(l10n.permissionAllowSession), findsNothing);
        expect(find.text(l10n.permissionAllowWorkspace), findsNothing);
        await tester.tap(find.byKey(const ValueKey('permission_option_always')));
        await tester.pumpAndSettle();
        expect(find.text(l10n.permissionAllowSession), findsOneWidget);
        expect(find.text(l10n.permissionAllowWorkspace), findsOneWidget);
        final alwaysRect = tester.getRect(find.byKey(const ValueKey('permission_option_always')));
        final menuTop = tester.getTopLeft(find.byKey(const ValueKey('permission_option_session'))).dy;
        expect(menuTop, greaterThanOrEqualTo(alwaysRect.bottom), reason: 'the always menu opens below the action row');
        await tester.tap(find.byKey(const ValueKey('permission_option_session')));
        await tester.pumpAndSettle();

        await tester.tap(find.byKey(const ValueKey('permission_option_always')));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const ValueKey('permission_option_workspace')));
        await tester.pumpAndSettle();
        expect(cubit.approved, ['req-perm:session', 'req-perm:workspace']);
      });

      testWidgets('clarifying short options layout ${locale.languageCode} $sizeName', (tester) async {
        final cubit = _RecordingInputCubit();
        addTearDown(cubit.close);
        await _pump(tester, cubit, _question(), size: size, locale: locale);

        _expectSharedFrame(tester);
        expect(find.text(l10n.clarifyingQuestionTitle), findsOneWidget);
        expect(find.text('1/1'), findsOneWidget);
        expect(find.byKey(const Key('dismiss_all_clarifying_questions_btn')), findsOneWidget);
        expect(find.text(l10n.backgroundTasksSkipAll), findsOneWidget);
        const items = {
          'opt1': Key('predefined_option_1'),
          'opt2': Key('predefined_option_2'),
          'custom': Key('custom_answer_option'),
          'skip': Key('skip_this_question_btn'),
        };
        expect(_readingOrder(tester, items, direction), ['opt1', 'opt2', 'custom', 'skip']);
        final progressRect = tester.getRect(find.byKey(const Key('clarifying_question_count')));
        final titleRect = tester.getRect(find.text(l10n.clarifyingQuestionTitle));
        expect((progressRect.center.dy - titleRect.center.dy).abs(), lessThan(8));
        final gap = isRtl ? titleRect.left - progressRect.right : progressRect.left - titleRect.right;
        expect(gap, inInclusiveRange(0, 16), reason: 'progress sits beside the title');
        final frame = tester.getRect(find.byType(WaitingCardFrame));
        final option1 = tester.getRect(find.byKey(const Key('predefined_option_1')));
        final option1Start = isRtl ? option1.right : option1.left;
        final frameStart = isRtl ? frame.right - 16 : frame.left + 16;
        expect(option1Start, closeTo(frameStart, 1.5), reason: 'options start at the card start');
        final skip = tester.getRect(find.byKey(const Key('skip_this_question_btn')));
        final custom = tester.getRect(find.byKey(const Key('custom_answer_option')));
        if (sizeName == 'desktop') {
          expect(
            (skip.center.dy - custom.center.dy).abs(),
            lessThan(8),
            reason: 'Skip shares the last row beside the custom answer when it fits',
          );
        } else {
          expect(skip.top, greaterThan(custom.bottom), reason: 'Skip drops below only when the row is too narrow');
        }
        expect(
          tester.widget<WaitingCardActionButton>(find.byKey(const Key('custom_answer_option'))).dashed,
          isTrue,
        );
        expect(custom.width, lessThan(frame.width - 32));
      });

      testWidgets('clarifying long options get one line each ${locale.languageCode} $sizeName', (tester) async {
        final cubit = _RecordingInputCubit();
        addTearDown(cubit.close);
        const longOptions = [
          'Use the existing workspace library and keep every published API stable without a new migration',
          'Add a separate package for the new storage layer and migrate every caller in the same release',
          'Keep one module with a small adapter and defer the split until the next compatibility window',
          'Create an isolated experimental module behind a feature flag and measure its cost first',
        ];
        await _pump(
          tester,
          cubit,
          _question(options: longOptions),
          size: size,
          locale: locale,
        );

        _expectSharedFrame(tester);
        const items = {
          'opt1': Key('predefined_option_1'),
          'opt2': Key('predefined_option_2'),
          'opt3': Key('predefined_option_3'),
          'opt4': Key('predefined_option_4'),
          'custom': Key('custom_answer_option'),
          'skip': Key('skip_this_question_btn'),
        };
        expect(_readingOrder(tester, items, direction), ['opt1', 'opt2', 'opt3', 'opt4', 'custom', 'skip']);
        var previousY = -1.0;
        for (var i = 1; i <= 4; i++) {
          final y = tester.getCenter(find.byKey(Key('predefined_option_$i'))).dy;
          expect(y, greaterThan(previousY));
          previousY = y;
        }
        final customRect = tester.getRect(find.byKey(const Key('custom_answer_option')));
        final skipRect = tester.getRect(find.byKey(const Key('skip_this_question_btn')));
        expect(skipRect.top, greaterThan(customRect.bottom));
        final optionWidth = tester.getSize(find.byKey(const Key('predefined_option_1'))).width;
        final cardWidth = tester.getSize(find.byType(WaitingCardFrame)).width;
        expect(optionWidth, greaterThan(cardWidth * 0.7));
        expect(
          customRect.width,
          greaterThan(cardWidth * 0.7),
          reason: 'long options make the custom answer full width',
        );
        expect(
          tester.widget<WaitingCardActionButton>(find.byKey(const Key('custom_answer_option'))).dashed,
          isTrue,
        );
      });

      testWidgets('secret card layout and action order ${locale.languageCode} $sizeName', (tester) async {
        final cubit = _RecordingInputCubit();
        addTearDown(cubit.close);
        await _pump(tester, cubit, _secret(), size: size, locale: locale);

        _expectSharedFrame(tester);
        expect(find.text(l10n.secretRequestTitle), findsOneWidget);
        expect(find.byKey(const Key('secret_request_reason')), findsOneWidget);
        expect(find.byKey(const Key('secret_input_TOKEN')), findsOneWidget);
        expect(find.text(l10n.secretRequestVaultNotice), findsOneWidget);
        expect(find.byIcon(Icons.shield_outlined), findsNothing, reason: 'the vault notice has no extra shield glyph');
        expect(
          tester.getTopLeft(find.text(l10n.secretRequestVaultNotice)).dy,
          greaterThan(tester.getTopLeft(find.byKey(const Key('secret_input_TOKEN'))).dy),
        );
        expect(
          _readingOrder(
            tester,
            const {
              'skip': Key('secret_request_skip_btn'),
              'save': Key('secret_request_save_btn'),
            },
            direction,
          ),
          ['skip', 'save'],
        );
        expect(
          tester.widget<WaitingCardActionButton>(find.byKey(const Key('secret_request_save_btn'))).emphasised,
          isTrue,
        );
        expect(
          tester.widget<WaitingCardActionButton>(find.byKey(const Key('secret_request_skip_btn'))).emphasised,
          isFalse,
        );
      });
    }
  }

  testWidgets('Skip shares the custom-answer row when it fits and drops only when narrow', (tester) async {
    final cubit = _RecordingInputCubit();
    addTearDown(cubit.close);
    final request = _question(options: const ['A', 'B']);

    await _pump(tester, cubit, request, size: const Size(800, 844), locale: const Locale('en'));
    final wideCustom = tester.getRect(find.byKey(const Key('custom_answer_option')));
    final wideSkip = tester.getRect(find.byKey(const Key('skip_this_question_btn')));
    expect((wideSkip.center.dy - wideCustom.center.dy).abs(), lessThan(8));
    expect(
      wideSkip.left > wideCustom.right || wideSkip.right < wideCustom.left,
      isTrue,
      reason: 'Skip sits directly beside the custom answer in reading order',
    );

    await _pump(tester, cubit, request, size: const Size(360, 844), locale: const Locale('en'));
    final narrowCustom = tester.getRect(find.byKey(const Key('custom_answer_option')));
    final narrowSkip = tester.getRect(find.byKey(const Key('skip_this_question_btn')));
    expect(narrowSkip.top, greaterThan(narrowCustom.bottom));
  });

  testWidgets('in custom answer mode Skip shares the Submit row when it fits', (tester) async {
    final cubit = _RecordingInputCubit();
    addTearDown(cubit.close);
    await _pump(tester, cubit, _question(), size: _phone, locale: const Locale('en'));
    await tester.tap(find.byKey(const Key('custom_answer_option')));
    await tester.pump();

    final submit = tester.getRect(find.byKey(const Key('submit_question_answer_btn')));
    final skip = tester.getRect(find.byKey(const Key('skip_this_question_btn')));
    expect((skip.center.dy - submit.center.dy).abs(), lessThan(8));
    expect(skip.left > submit.right || skip.right < submit.left, isTrue);
  });

  for (final locale in const [Locale('en'), Locale('ar')]) {
    for (final (sizeName, size) in matrix) {
      testWidgets('waiting cards never overflow at double text size ${locale.languageCode} $sizeName', (tester) async {
        for (final request in [_permission(), _question(), _secret()]) {
          final cubit = _RecordingInputCubit();
          addTearDown(cubit.close);
          await _pump(tester, cubit, request, size: size, locale: locale, textScale: 2.0);
          expect(tester.takeException(), isNull, reason: '${request.requestId} at double text size');
          if (request.toolName == 'system_ask_user') {
            await tester.ensureVisible(find.byKey(const Key('custom_answer_option')));
            await tester.tap(find.byKey(const Key('custom_answer_option')));
            await tester.pump();
            expect(tester.takeException(), isNull, reason: 'custom question mode at double text size');
          }
        }
      });
    }
  }

  testWidgets('skip all questions sends the old payload for every question', (tester) async {
    final cubit = _RecordingInputCubit();
    addTearDown(cubit.close);
    final request = DeviceSuspendedRequest(
      requestId: 'req-multi',
      sessionId: 'session-1',
      toolName: 'system_ask_user',
      permissionClass: 'clarification',
      scope: 'session',
      workspaceId: null,
      workspaceName: null,
      workspacePath: null,
      toolInput: const {
        'questions': [
          {
            'question': 'First?',
            'options': ['A'],
          },
          {
            'question': 'Second?',
            'options': ['B'],
          },
        ],
      },
      tool: const {'name': 'system_ask_user'},
    );
    await _pump(tester, cubit, request, size: _phone, locale: const Locale('en'));

    await tester.tap(find.byKey(const Key('dismiss_all_clarifying_questions_btn')));
    await tester.pump();

    expect(cubit.answers, hasLength(1));
    expect(cubit.answers.single['requestId'], 'req-multi');
    expect(jsonDecode(cubit.answers.single['answer']!), [
      {'question': 'First?', 'answer': 'user skipped this questions'},
      {'question': 'Second?', 'answer': 'user skipped this questions'},
    ]);
  });

  testWidgets('clarifying answers send exact payloads for option, custom, and skip', (tester) async {
    final cubit = _RecordingInputCubit();
    addTearDown(cubit.close);
    await _pump(tester, cubit, _question(), size: _phone, locale: const Locale('en'));

    await tester.tap(find.byKey(const Key('custom_answer_option')));
    await tester.pump();
    expect(find.byKey(const Key('clarifying_question_input')), findsOneWidget);
    await tester.enterText(find.byKey(const Key('clarifying_question_input')), 'Ship it');
    await tester.tap(find.byKey(const Key('submit_question_answer_btn')));
    await tester.pump();

    await tester.tap(find.byKey(const Key('predefined_option_2')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('skip_this_question_btn')));
    await tester.pump();

    expect(cubit.answers, hasLength(3));
    for (final entry in cubit.answers) {
      expect(entry['requestId'], 'req-q');
    }
    expect(jsonDecode(cubit.answers[0]['answer']!), [
      {'question': 'Which mode?', 'answer': 'Ship it'},
    ]);
    expect(jsonDecode(cubit.answers[1]['answer']!), [
      {'question': 'Which mode?', 'answer': 'Safe'},
    ]);
    expect(jsonDecode(cubit.answers[2]['answer']!), [
      {'question': 'Which mode?', 'answer': 'user skipped this question'},
    ]);
  });

  testWidgets('permission allow once sends once and deny reveals then hides its optional comment', (tester) async {
    final cubit = _RecordingInputCubit();
    addTearDown(cubit.close);
    await _pump(tester, cubit, _permission(), size: _phone, locale: const Locale('en'));

    await tester.tap(find.byKey(const ValueKey('permission_option_once')));
    await tester.pump();
    expect(cubit.approved, ['req-perm:once']);

    expect(find.byKey(const ValueKey('permission_deny_comment_input')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('permission_option_deny')));
    await tester.pump();
    expect(find.byKey(const ValueKey('permission_deny_comment_input')), findsOneWidget);
    expect(find.byKey(const ValueKey('permission_deny_submit_button')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('permission_option_deny')));
    await tester.pump();
    expect(find.byKey(const ValueKey('permission_deny_comment_input')), findsNothing);
    expect(cubit.denied, isEmpty);

    await tester.tap(find.byKey(const ValueKey('permission_option_deny')));
    await tester.pump();
    await tester.enterText(find.byKey(const ValueKey('permission_deny_comment_input')), 'Use ripgrep');
    await tester.tap(find.byKey(const ValueKey('permission_deny_submit_button')));
    await tester.pump();
    expect(cubit.denied, ['req-perm:Use ripgrep']);
    expect(find.byKey(const ValueKey('permission_deny_comment_input')), findsNothing);
  });

  testWidgets('secret save and skip send exact responses', (tester) async {
    final cubit = _RecordingInputCubit();
    addTearDown(cubit.close);
    await _pump(tester, cubit, _secret(), size: _phone, locale: const Locale('en'));

    await tester.enterText(find.byKey(const Key('secret_input_TOKEN')), 'sk-test');
    await tester.tap(find.byKey(const Key('secret_request_save_btn')));
    await tester.pump();
    expect(cubit.secrets, [
      {
        'requestId': 'req-secret',
        'values': {'TOKEN': 'sk-test'},
      },
    ]);

    await tester.tap(find.byKey(const Key('secret_request_skip_btn')));
    await tester.pump();
    expect(cubit.denied, ['req-secret:']);
  });
}
