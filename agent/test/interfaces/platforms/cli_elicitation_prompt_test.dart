import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:sanad_agent/interfaces/platforms/cli_elicitation_prompt.dart';
import 'package:test/test.dart';

class _ScriptedInput implements CliElicitationInput {
  _ScriptedInput({
    List<String?> lines = const [],
    List<int> selections = const [],
    this.interactive = true,
  }) : _lines = List<String?>.from(lines),
       _selections = List<int>.from(selections);

  final List<String?> _lines;
  final List<int> _selections;
  final bool interactive;
  final List<({String prompt, bool secret})> reads = [];
  final List<List<String>> presentedOptions = [];
  int _lineIndex = 0;
  int _selectionIndex = 0;

  @override
  bool get isInteractive => interactive;

  @override
  Future<String?> readLine({
    required String prompt,
    required bool secret,
  }) async {
    reads.add((prompt: prompt, secret: secret));
    if (_lineIndex >= _lines.length) {
      return null;
    }
    return _lines[_lineIndex++];
  }

  @override
  Future<int> selectOption({
    required String title,
    required List<String> options,
    int defaultIndex = 0,
    Map<String, int>? shortcutMap,
  }) async {
    presentedOptions.add(List<String>.from(options));
    if (_selectionIndex >= _selections.length) return -1;
    return _selections[_selectionIndex++];
  }
}

McpElicitationRequest _request(
  Map<String, dynamic> properties, {
  List<String> required = const [],
  String serverName = 'custom_server',
  String message = 'Provide the requested details?',
}) {
  final parsed = McpElicitationRequest.parseParams(
    {
      'mode': 'form',
      'message': message,
      'requestedSchema': {
        'type': 'object',
        'properties': properties,
        'required': required,
      },
    },
    serverName: serverName,
  );
  expect(parsed.isSuccess, isTrue, reason: parsed.failureCode);
  return parsed.request!;
}

void main() {
  group('CliElicitationFieldParser', () {
    McpElicitationField testField(String type, {Map<String, dynamic> extra = const {}}) {
      final request = _request({
        'field': {'type': type, 'title': 'Field', ...extra},
      }, required: ['field']);
      return request.fields.single;
    }

    test('parses booleans, numbers, enums, and strings with schema validation', () {
      final boolean = CliElicitationFieldParser.parse(
        testField('boolean'),
        'yes',
      );
      expect(boolean.isValid, isTrue);
      expect(boolean.value, isTrue);

      final integer = CliElicitationFieldParser.parse(
        testField('integer', extra: {'minimum': 1, 'maximum': 5}),
        '3',
      );
      expect(integer.isValid, isTrue);
      expect(integer.value, 3);

      final outOfRange = CliElicitationFieldParser.parse(
        testField('integer', extra: {'minimum': 1, 'maximum': 5}),
        '9',
      );
      expect(outOfRange.isValid, isFalse);
      expect(outOfRange.error, 'value is outside the allowed range');

      final number = CliElicitationFieldParser.parse(testField('number'), '1.5');
      expect(number.isValid, isTrue);
      expect(number.value, 1.5);

      final choice = testField(
        'string',
        extra: {
          'enum': ['alpha', 'beta'],
          'enumNames': ['Alpha', 'Beta'],
        },
      );
      expect(CliElicitationFieldParser.parse(choice, '2').value, 'beta');
      expect(CliElicitationFieldParser.parse(choice, 'Alpha').value, 'alpha');
      expect(CliElicitationFieldParser.parse(choice, 'beta').value, 'beta');
      expect(CliElicitationFieldParser.parse(choice, 'gamma').isValid, isFalse);

      final email = testField('string', extra: {'format': 'email'});
      expect(CliElicitationFieldParser.parse(email, 'invalid').isValid, isFalse);
      expect(
        CliElicitationFieldParser.parse(email, 'person@example.com').value,
        'person@example.com',
      );

      final optional = _request({
        'note': {'type': 'string', 'title': 'Note'},
      }).fields.single;
      final skipped = CliElicitationFieldParser.parse(optional, '');
      expect(skipped.isValid, isTrue);
      expect(skipped.include, isFalse);
    });
  });

  group('CliElicitationPrompt', () {
    test('zero-field confirmation accepts empty content when confirmed', () async {
      final input = _ScriptedInput(selections: [0]);
      final output = StringBuffer();
      final response = await CliElicitationPrompt.prompt(
        request: _request(<String, dynamic>{}),
        input: input,
        output: output,
      );

      expect(response.action, McpElicitation.actionAccept);
      expect(response.content, <String, dynamic>{});
      expect(input.presentedOptions.single, ['Yes', 'No', 'Cancel']);
      expect(output.toString(), contains('custom_server'));
      expect(output.toString(), contains('Elicitation accepted.'));
    });

    test('zero-field confirmation declines and cancels explicitly', () async {
      for (final entry in {
        1: McpElicitation.actionDecline,
        2: McpElicitation.actionCancel,
        -1: McpElicitation.actionDecline,
      }.entries) {
        final input = _ScriptedInput(selections: [entry.key]);
        final response = await CliElicitationPrompt.prompt(
          request: _request(<String, dynamic>{}),
          input: input,
          output: StringBuffer(),
        );
        expect(response.action, entry.value);
        expect(response.content, isNull);
      }
    });

    test('typed form renders all field kinds, skips optional fields, and masks secret input', () async {
      final request = _request(
        {
          'recipient': {'type': 'string', 'title': 'Recipient', 'format': 'email'},
          'choice': {
            'type': 'string',
            'title': 'Choice',
            'enum': ['alpha', 'beta'],
            'enumNames': ['Alpha', 'Beta'],
          },
          'confirm': {'type': 'boolean', 'title': 'Confirm'},
          'count': {
            'type': 'integer',
            'title': 'Count',
            'minimum': 1,
            'maximum': 5,
          },
          'ratio': {
            'type': 'number',
            'title': 'Ratio',
            'minimum': 0,
            'maximum': 10,
          },
          'note': {'type': 'string', 'title': 'Note'},
          'api_key': {'type': 'string', 'title': 'API Key', 'format': 'password'},
        },
        required: ['recipient', 'choice', 'confirm', 'count', 'ratio', 'api_key'],
      );
      const secretValue = 'top-secret-value';
      final input = _ScriptedInput(
        lines: [
          'person@example.com',
          '2',
          'y',
          '3',
          '1.5',
          '',
          secretValue,
        ],
      );
      final output = StringBuffer();
      final response = await CliElicitationPrompt.prompt(
        request: request,
        input: input,
        output: output,
      );

      expect(response.action, McpElicitation.actionAccept);
      expect(response.content, {
        'recipient': 'person@example.com',
        'choice': 'beta',
        'confirm': true,
        'count': 3,
        'ratio': 1.5,
        'api_key': secretValue,
      });
      expect(input.reads.map((read) => read.secret).toList(), [
        false,
        false,
        false,
        false,
        false,
        false,
        true,
      ]);
      final rendered = output.toString();
      expect(rendered, contains('[1] Alpha (alpha)'));
      expect(rendered, contains('[2] Beta (beta)'));
      expect(rendered, contains('hidden input'));
      expect(rendered, isNot(contains(secretValue)));
    });

    test('invalid input re-prompts without echoing the rejected value', () async {
      final request = _request(
        {
          'recipient': {
            'type': 'string',
            'title': 'Recipient',
            'format': 'email',
          },
        },
        required: ['recipient'],
      );
      final input = _ScriptedInput(
        lines: ['not-an-email', 'person@example.com'],
      );
      final output = StringBuffer();
      final response = await CliElicitationPrompt.prompt(
        request: request,
        input: input,
        output: output,
      );

      expect(response.action, McpElicitation.actionAccept);
      expect(response.content, {'recipient': 'person@example.com'});
      expect(input.reads.length, 2);
      final rendered = output.toString();
      expect(rendered, contains('Invalid value for Recipient'));
      expect(rendered, contains('value does not match the required format'));
      expect(rendered, isNot(contains('not-an-email')));
    });

    test('control words decline or cancel typed forms', () async {
      final request = _request(
        {
          'recipient': {
            'type': 'string',
            'title': 'Recipient',
            'format': 'email',
          },
        },
        required: ['recipient'],
      );
      final declined = await CliElicitationPrompt.prompt(
        request: request,
        input: _ScriptedInput(lines: ['decline']),
        output: StringBuffer(),
      );
      expect(declined.action, McpElicitation.actionDecline);

      final cancelled = await CliElicitationPrompt.prompt(
        request: request,
        input: _ScriptedInput(lines: ['cancel']),
        output: StringBuffer(),
      );
      expect(cancelled.action, McpElicitation.actionCancel);
    });

    test('EOF declines typed and zero-field prompts', () async {
      final fieldRequest = _request(
        {
          'recipient': {
            'type': 'string',
            'title': 'Recipient',
            'format': 'email',
          },
        },
        required: ['recipient'],
      );
      final eofOutput = StringBuffer();
      final eofResponse = await CliElicitationPrompt.prompt(
        request: fieldRequest,
        input: _ScriptedInput(lines: [null]),
        output: eofOutput,
      );
      expect(eofResponse.action, McpElicitation.actionDecline);
      expect(eofOutput.toString(), contains('Elicitation declined.'));

      final confirmationResponse = await CliElicitationPrompt.prompt(
        request: _request(<String, dynamic>{}),
        input: _ScriptedInput(selections: []),
        output: StringBuffer(),
      );
      expect(confirmationResponse.action, McpElicitation.actionDecline);
    });

    test('non-interactive input declines without attempting to read', () async {
      final input = _ScriptedInput(lines: ['person@example.com'], interactive: false);
      final response = await CliElicitationPrompt.prompt(
        request: _request(
          {
            'recipient': {
              'type': 'string',
              'title': 'Recipient',
              'format': 'email',
            },
          },
          required: ['recipient'],
        ),
        input: input,
        output: StringBuffer(),
      );
      expect(response.action, McpElicitation.actionDecline);
      expect(input.reads, isEmpty);
    });
  });
}
