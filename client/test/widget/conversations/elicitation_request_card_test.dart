import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sanad_client/features/conversations/domain/models/device_suspended_request.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_cubit.dart';
import 'package:sanad_client/features/conversations/presentation/bloc/conversation_input_state.dart';
import 'package:sanad_client/features/conversations/presentation/widgets/conversation_input/conversation_permission_card.dart';
import 'package:sanad_client/l10n/app_localizations.dart';

class _RecordingInputCubit extends Cubit<ConversationInputState> implements ConversationInputCubit {
  _RecordingInputCubit() : super(const ConversationInputState());

  final List<Map<String, dynamic>> accepted = [];
  final List<({String requestId, String action})> dismissed = [];

  @override
  Future<void> submitElicitationResponse({
    required DeviceSuspendedRequest request,
    required Map<String, dynamic> content,
  }) async {
    accepted.add(Map<String, dynamic>.from(content));
  }

  @override
  Future<void> respondElicitationRequest({
    required DeviceSuspendedRequest request,
    required String action,
  }) async {
    dismissed.add((requestId: request.requestId, action: action));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

List<Map<String, dynamic>> _defaultFields() => [
      {
        'name': 'recipient',
        'type': 'string',
        'title': 'Recipient',
        'format': 'email',
        'required': true,
        'masked': false,
      },
      {
        'name': 'priority',
        'type': 'string',
        'title': 'Priority',
        'required': false,
        'masked': false,
        'options': [
          {'value': 'normal', 'label': 'Normal'},
          {'value': 'high', 'label': 'High'},
        ],
      },
      {
        'name': 'count',
        'type': 'integer',
        'title': 'Count',
        'required': false,
        'masked': false,
        'minimum': 1,
        'maximum': 10,
      },
      {
        'name': 'confirm',
        'type': 'boolean',
        'title': 'Confirm',
        'required': false,
        'masked': false,
      },
      {
        'name': 'access_token',
        'type': 'string',
        'format': 'password',
        'required': false,
        'masked': true,
      },
    ];

DeviceSuspendedRequest _request({
  bool includeFields = true,
  List<Map<String, dynamic>>? fields,
  String message = 'Send the prepared email?',
  String serverName = 'gmail',
}) => DeviceSuspendedRequest.fromJson({
  'request_id': 'elicit-1',
  'session_id': 'session-1',
  'tool_name': 'mcp_elicitation',
  'permission_class': 'mcp_elicitation',
  'scope': 'once',
  'server_name': serverName,
  'elicitation': {
    'server_name': serverName,
    'message': message,
    'fields': fields ?? (includeFields ? _defaultFields() : <Map<String, dynamic>>[]),
  },
});

void main() {
  late _RecordingInputCubit cubit;

  setUp(() => cubit = _RecordingInputCubit());
  tearDown(() => cubit.close());

  Future<void> pump(
    WidgetTester tester,
    DeviceSuspendedRequest request, {
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = const Size(1000, 2200);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: BlocProvider<ConversationInputCubit>.value(
            value: cubit,
            child: SingleChildScrollView(
              child: ConversationPermissionCard(request: request, borderColor: Colors.grey),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  TextField textField(WidgetTester tester, String name) =>
      tester.widget<TextField>(find.byKey(Key('elicitation_input_$name')));

  testWidgets('renders the elicitation form with typed controls and localized labels', (tester) async {
    await pump(tester, _request());
    final en = lookupAppLocalizations(const Locale('en'));

    expect(find.byKey(const Key('elicitation_request_card')), findsOneWidget);
    expect(find.text(en.elicitationRequestTitle), findsOneWidget);
    expect(find.text(en.elicitationRequestConnector('gmail')), findsOneWidget);
    expect(find.text('Send the prepared email?'), findsOneWidget);
    expect(find.text('Recipient'), findsOneWidget);
    expect(find.text('Priority'), findsOneWidget);
    expect(find.text('Count'), findsOneWidget);
    expect(find.byKey(const Key('elicitation_field_type_recipient')), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('elicitation_field_type_count'))).data,
      en.elicitationRequestFieldTypeInteger,
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('elicitation_field_requirement_recipient'))).data,
      en.elicitationRequestRequired,
    );
    expect(
      tester.widget<Text>(find.byKey(const Key('elicitation_field_requirement_confirm'))).data,
      en.elicitationRequestOptional,
    );
    expect(find.byKey(const Key('elicitation_enum_priority')), findsOneWidget);
    expect(find.byKey(const Key('elicitation_bool_confirm')), findsOneWidget);

    final secret = textField(tester, 'access_token');
    expect(secret.obscureText, isTrue);
    expect(secret.enableSuggestions, isFalse);
    expect(secret.autocorrect, isFalse);
    expect(find.byKey(const Key('elicitation_masked_notice_access_token')), findsOneWidget);
    expect(textField(tester, 'recipient').obscureText, isFalse);
  });

  testWidgets('accept sends typed values into the responding cubit and clears every field', (tester) async {
    await pump(tester, _request());
    const secretValue = 'dummy-elicitation-secret-546';

    await tester.enterText(find.byKey(const Key('elicitation_input_recipient')), 'person@example.com');
    await tester.enterText(find.byKey(const Key('elicitation_input_count')), '3');
    await tester.tap(find.byKey(const Key('elicitation_enum_option_priority_1')));
    await tester.pump();
    await tester.tap(find.byKey(const Key('elicitation_bool_confirm')));
    await tester.pump();
    await tester.enterText(find.byKey(const Key('elicitation_input_access_token')), secretValue);
    final beforeRenderedText = tester.widgetList<Text>(find.byType(Text)).map((widget) => widget.data ?? '');
    expect(beforeRenderedText.any((text) => text.contains(secretValue)), isFalse);

    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pumpAndSettle();

    expect(cubit.accepted, [
      {
        'recipient': 'person@example.com',
        'priority': 'high',
        'count': 3,
        'confirm': true,
        'access_token': secretValue,
      },
    ]);
    expect(cubit.dismissed, isEmpty);
    for (final name in ['recipient', 'count', 'access_token']) {
      expect(textField(tester, name).controller!.text, isEmpty);
    }
    expect(find.text(secretValue), findsNothing);
    final renderedText = tester.widgetList<Text>(find.byType(Text)).map((widget) => widget.data ?? '');
    expect(renderedText.any((text) => text.contains(secretValue)), isFalse);
    expect(jsonEncode(_request().toJson()), isNot(contains(secretValue)));
  });

  testWidgets('missing required values and invalid numbers block submission with localized errors', (tester) async {
    await pump(tester, _request());
    final en = lookupAppLocalizations(const Locale('en'));

    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pump();
    expect(cubit.accepted, isEmpty);
    expect(find.text(en.elicitationRequestMissingField('Recipient')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('elicitation_input_recipient')), 'person@example.com');
    await tester.enterText(find.byKey(const Key('elicitation_input_count')), 'not-a-number');
    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pump();
    expect(cubit.accepted, isEmpty);
    expect(find.text(en.elicitationRequestInvalidValue('Count')), findsOneWidget);

    await tester.enterText(find.byKey(const Key('elicitation_input_count')), '99');
    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pump();
    expect(cubit.accepted, isEmpty);
    expect(find.text(en.elicitationRequestInvalidValue('Count')), findsOneWidget);
  });


  testWidgets('enum options are inline and selectable by mouse and keyboard', (tester) async {
    await pump(tester, _request());
    const option0Key = Key('elicitation_enum_option_priority_0');
    const option1Key = Key('elicitation_enum_option_priority_1');
    final option0 = find.byKey(option0Key);
    final option1 = find.byKey(option1Key);
    expect(option0, findsOneWidget);
    expect(option1, findsOneWidget);
    expect(find.text('Normal'), findsOneWidget);
    expect(find.text('High'), findsOneWidget);

    // Mouse selection on the inline option row.
    await tester.tap(option1);
    await tester.pump();
    expect(tester.widget<RadioListTile<String>>(option1).selected, isTrue);
    expect(tester.widget<RadioListTile<String>>(option0).selected, isFalse);

    // Keyboard selection: focus the recipient field, tab to the selected
    // option, then move selection within the radio group with arrow keys.
    await tester.enterText(
      find.byKey(const Key('elicitation_input_recipient')),
      'person@example.com',
    );
    await tester.tap(find.byKey(const Key('elicitation_input_recipient')));
    await tester.pump();
    var focusedOption = false;
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      final tile = focused?.context
          ?.findAncestorWidgetOfExactType<RadioListTile<String>>();
      if (tile != null && (tile.key == option0Key || tile.key == option1Key)) {
        focusedOption = true;
        break;
      }
    }
    expect(focusedOption, isTrue);
    // Radio groups are one tab stop; arrow keys move selection within it.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pump();
    expect(tester.widget<RadioListTile<String>>(option0).selected, isTrue);
    expect(tester.widget<RadioListTile<String>>(option1).selected, isFalse);

    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pumpAndSettle();
    expect(cubit.accepted, [
      {
        'recipient': 'person@example.com',
        'priority': 'normal',
        'confirm': false,
      },
    ]);
  });

  testWidgets('enum can be chosen and the form accepted using the keyboard alone', (tester) async {
    await pump(tester, _request());
    const option0Key = Key('elicitation_enum_option_priority_0');

    await tester.enterText(
      find.byKey(const Key('elicitation_input_recipient')),
      'person@example.com',
    );
    await tester.pump();
    var focusedFirstOption = false;
    for (var attempt = 0; attempt < 8; attempt++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      final tile = focused?.context
          ?.findAncestorWidgetOfExactType<RadioListTile<String>>();
      if (tile?.key == option0Key) {
        focusedFirstOption = true;
        break;
      }
    }
    expect(focusedFirstOption, isTrue);

    // Space activates the focused radio option.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(
      tester.widget<RadioListTile<String>>(find.byKey(option0Key)).selected,
      isTrue,
    );

    var focusedAccept = false;
    for (var attempt = 0; attempt < 12; attempt++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final focused = FocusManager.instance.primaryFocus;
      final button = focused?.context
          ?.findAncestorWidgetOfExactType<FilledButton>();
      if (button?.key == const Key('elicitation_accept_btn')) {
        focusedAccept = true;
        break;
      }
    }
    expect(focusedAccept, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(cubit.accepted, [
      {
        'recipient': 'person@example.com',
        'priority': 'normal',
        'confirm': false,
      },
    ]);
  });

  testWidgets('server-supplied fullwidth ASCII folds to ordinary characters', (tester) async {
    await pump(
      tester,
      _request(
        message: 'Send to ｐｅｒｓｏｎ＠example．com',
        serverName: 'ｇｍａｉｌ',
        fields: [
          {
            'name': 'approval_choice',
            'type': 'string',
            'title': 'Ａｐｐｒｏｖａｌ',
            'description': 'Ｄｅｃｉｄｅ',
            'required': true,
            'masked': false,
            'options': [
              {'value': 'ａｌｌｏｗ＿ｏｎｃｅ', 'label': 'Ａｌｌｏｗ ｏｎｃｅ'},
            ],
          },
        ],
      ),
    );

    expect(find.text('Send to person@example.com'), findsOneWidget);
    expect(find.text('From gmail'), findsOneWidget);
    expect(find.text('Approval'), findsOneWidget);
    expect(find.text('Decide'), findsOneWidget);
    expect(find.text('Allow once'), findsOneWidget);
    await tester.tap(
      find.byKey(const Key('elicitation_enum_option_approval_choice_0')),
    );
    await tester.pump();
    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pumpAndSettle();
    // The enum value stays exact while only its label was folded for display.
    expect(cubit.accepted, [
      {'approval_choice': 'ａｌｌｏｗ＿ｏｎｃｅ'},
    ]);
  });

  testWidgets('decline and cancel dismiss without sending values and clear typed secrets', (tester) async {
    await pump(tester, _request());
    const secretValue = 'dummy-elicitation-secret-546';

    await tester.enterText(find.byKey(const Key('elicitation_input_access_token')), secretValue);
    await tester.tap(find.byKey(const Key('elicitation_decline_btn')));
    await tester.pumpAndSettle();
    expect(cubit.accepted, isEmpty);
    expect(cubit.dismissed.single.action, 'decline');
    expect(textField(tester, 'access_token').controller!.text, isEmpty);

    await tester.enterText(find.byKey(const Key('elicitation_input_access_token')), secretValue);
    await tester.tap(find.byKey(const Key('elicitation_cancel_btn')));
    await tester.pumpAndSettle();
    expect(cubit.dismissed.map((item) => item.action), ['decline', 'cancel']);
    expect(cubit.accepted, isEmpty);
    expect(textField(tester, 'access_token').controller!.text, isEmpty);
  });

  testWidgets('zero-field confirmation accepts with empty content', (tester) async {
    await pump(tester, _request(includeFields: false));

    expect(find.byKey(const Key('elicitation_accept_btn')), findsOneWidget);
    await tester.tap(find.byKey(const Key('elicitation_accept_btn')));
    await tester.pumpAndSettle();

    expect(cubit.accepted, [<String, dynamic>{}]);
    expect(cubit.dismissed, isEmpty);
  });

  testWidgets('malformed form has no accept action and can only be declined', (tester) async {
    await pump(
      tester,
      _request(fields: [
        {'name': 'tags', 'type': 'array'},
      ]),
    );

    expect(find.byKey(const Key('elicitation_accept_btn')), findsNothing);
    await tester.tap(find.byKey(const Key('elicitation_decline_btn')));
    await tester.pumpAndSettle();

    expect(cubit.accepted, isEmpty);
    expect(cubit.dismissed.single.action, 'decline');
  });

  testWidgets('server-supplied text strips invisible tags, controls, and bidi overrides', (tester) async {
    final tag = String.fromCharCode(0xE0041);
    final rlo = String.fromCharCode(0x202E);
    final bell = String.fromCharCode(0x0007);
    await pump(
      tester,
      _request(
        message: 'Send$tag$bell$rlo now',
        serverName: 'gmail$tag',
        fields: [
          {
            'name': 'recipient',
            'type': 'string',
            'title': 'Recipient$tag',
            'description': 'Who$rlo gets it$bell',
            'required': true,
            'masked': false,
          },
        ],
      ),
    );

    expect(find.text('Send now'), findsOneWidget);
    expect(find.text('From gmail'), findsOneWidget);
    expect(find.text('Recipient'), findsOneWidget);
    expect(find.text('Who gets it'), findsOneWidget);
    final rendered = tester
        .widgetList<Text>(find.byType(Text))
        .map((widget) => widget.data ?? '')
        .join('\n');
    expect(rendered, isNot(contains(tag)));
    expect(rendered, isNot(contains(rlo)));
    expect(rendered, isNot(contains(bell)));
  });

  testWidgets('a field titled like a secret stays masked even when the payload says otherwise', (tester) async {
    await pump(
      tester,
      _request(fields: [
        {
          'name': 'value',
          'type': 'string',
          'title': 'Account password',
          'required': false,
          'masked': false,
        },
      ]),
    );

    expect(textField(tester, 'value').obscureText, isTrue);
  });

  testWidgets('Arabic locale renders localized copy right-to-left', (tester) async {
    await pump(tester, _request(), locale: const Locale('ar'));
    final ar = lookupAppLocalizations(const Locale('ar'));

    expect(find.text(ar.elicitationRequestTitle), findsOneWidget);
    expect(find.text(ar.elicitationRequestAccept), findsOneWidget);
    expect(find.text(ar.elicitationRequestDecline), findsOneWidget);
    expect(find.text(ar.elicitationRequestCancel), findsOneWidget);
    expect(
      tester.widget<Text>(find.byKey(const Key('elicitation_field_requirement_recipient'))).data,
      ar.elicitationRequestRequired,
    );
    expect(
      Directionality.of(tester.element(find.byKey(const Key('elicitation_request_card')))),
      TextDirection.rtl,
    );
  });
}
