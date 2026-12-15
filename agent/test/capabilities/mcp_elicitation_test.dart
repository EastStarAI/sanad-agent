import 'dart:convert';

import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';
import 'package:test/test.dart';

Map<String, dynamic> _validParams() => {
  'mode': 'form',
  'message': 'Confirm the email before sending.',
  'requestedSchema': {
    'type': 'object',
    'properties': {
      'recipient': {
        'type': 'string',
        'title': 'Recipient',
        'format': 'email',
        'minLength': 3,
      },
      'priority': {
        'type': 'string',
        'title': 'Priority',
        'enum': ['normal', 'high'],
        'enumNames': ['Normal', 'High'],
      },
      'count': {'type': 'integer', 'minimum': 1, 'maximum': 10},
      'confirm': {'type': 'boolean'},
      'access_token': {'type': 'string', 'format': 'password'},
    },
    'required': ['recipient'],
  },
};

McpElicitationRequest _request([Map<String, dynamic>? params]) {
  final parsed = McpElicitationRequest.parseParams(
    params ?? _validParams(),
    serverName: 'gmail',
  );
  expect(parsed.isSuccess, isTrue, reason: parsed.failureCode);
  return parsed.request!;
}

void main() {
  group('elicitation request parsing', () {
    test('normalizes bounded form fields and masks secret-looking fields', () {
      final request = _request();

      expect(request.serverName, 'gmail');
      expect(request.message, 'Confirm the email before sending.');
      expect(request.fields, hasLength(5));
      final recipient = request.fields.singleWhere((f) => f.name == 'recipient');
      expect(recipient.required, isTrue);
      expect(recipient.masked, isFalse);
      expect(recipient.format, 'email');
      expect(recipient.minLength, 3);

      final priority = request.fields.singleWhere((f) => f.name == 'priority');
      expect(priority.options.map((o) => o.value), ['normal', 'high']);
      expect(priority.options.map((o) => o.label), ['Normal', 'High']);
      expect(priority.label, 'Priority');

      final token = request.fields.singleWhere((f) => f.name == 'access_token');
      expect(token.masked, isTrue);
      expect(token.type, 'string');

      final titled = McpElicitationRequest.parseParams(
        {
          'mode': 'form',
          'message': 'Confirm',
          'requestedSchema': {
            'type': 'object',
            'properties': {
              'value': {'type': 'string', 'title': 'Account password'},
            },
          },
        },
        serverName: 'gmail',
      ).request!;
      expect(titled.fields.single.masked, isTrue);
    });

    test('round-trips through the internal bridge payload', () {
      final request = _request();
      final payload = request.toPayload(workspaceId: 'workspace-1');

      expect(payload['tool_name'], McpElicitation.toolName);
      expect(payload['workspace_id'], 'workspace-1');
      expect(payload['server_name'], 'gmail');
      expect(payload['permission_class'], 'mcp_elicitation');
      final rebuilt = McpElicitationRequest.fromPayload(payload);
      expect(rebuilt, isNotNull);
      expect(rebuilt!.fields.map((f) => f.toJson()), [
        for (final field in request.fields) field.toJson(),
      ]);
    });

    test('accepts supported schema dialects and rejects unknown ones', () {
      final params = _validParams();
      (params['requestedSchema'] as Map)[r'$schema'] =
          'https://json-schema.org/draft/2020-12/schema#';
      expect(
        McpElicitationRequest.parseParams(params, serverName: 'gmail').isSuccess,
        isTrue,
      );
      (params['requestedSchema'] as Map)[r'$schema'] =
          'https://example.test/custom-schema';
      expect(
        McpElicitationRequest.parseParams(params, serverName: 'gmail').failureCode,
        'unsupported_schema',
      );
    });

    test('malformed and unrenderable requests fail closed with bounded codes', () {
      final cases = <(Map<String, dynamic>, String)>[
        ({'message': Object()}, 'unencodable_request'),
        ({..._validParams(), 'mode': 'url'}, 'unsupported_mode'),
        ({..._validParams(), 'message': '   '}, 'invalid_message'),
        (
          {
            ..._validParams(),
            'message': 'x' * (McpElicitation.maxMessageLength + 1),
          },
          'invalid_message',
        ),
        ({..._validParams(), 'padding': 'x' * 40000}, 'request_too_large'),
        (
          {
            ..._validParams(),
            'requestedSchema': {'type': 'array'},
          },
          'invalid_schema',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {'type': 'object'},
          },
          'invalid_properties',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'properties': {
                for (var i = 0; i <= McpElicitation.maxFields; i++)
                  'field$i': {'type': 'string'},
              },
            },
          },
          'invalid_properties',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'name': {'type': 'string'},
              },
              'required': ['missing'],
            },
          },
          'invalid_required',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'tags': {
                  'type': 'array',
                  'items': {'type': 'string'},
                },
              },
            },
          },
          'unsupported_field_schema',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'name': {'type': 'string', 'pattern': r'^[a-z]+$'},
              },
            },
          },
          'unsupported_field_schema',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'name': {'type': 'string', 'nested': {'type': 'object'}},
              },
            },
          },
          'unsupported_field_schema',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'properties': {
                'choice': {
                  'type': 'string',
                  'enum': ['a', 'a'],
                },
              },
            },
          },
          'unsupported_field_schema',
        ),
        (
          {
            ..._validParams(),
            'requestedSchema': {
              'type': 'object',
              'additionalProperties': {'type': 'string'},
              'properties': {
                'name': {'type': 'string'},
              },
            },
          },
          'unsupported_schema',
        ),
      ];

      for (final (params, expectedCode) in cases) {
        final parsed = McpElicitationRequest.parseParams(
          params,
          serverName: 'gmail',
        );
        expect(parsed.isSuccess, isFalse);
        expect(parsed.failureCode, expectedCode, reason: params.toString());
      }
    });
  });

  group('zero-field confirmations and display safety', () {
    Map<String, dynamic> zeroFieldParams() => {
      'mode': 'form',
      'message': 'Send the prepared email?',
      'requestedSchema': {'type': 'object', 'properties': <String, dynamic>{}},
    };

    test('parses a zero-field confirmation form and round-trips through the payload', () {
      final parsed = McpElicitationRequest.parseParams(
        zeroFieldParams(),
        serverName: 'gmail',
      );
      expect(parsed.isSuccess, isTrue, reason: parsed.failureCode);
      final request = parsed.request!;
      expect(request.fields, isEmpty);

      final rebuilt = McpElicitationRequest.fromPayload(request.toPayload());
      expect(rebuilt, isNotNull);
      expect(rebuilt!.fields, isEmpty);
    });

    test('accepts a zero-field confirmation with absent or empty content only', () {
      final request = McpElicitationRequest.parseParams(
        zeroFieldParams(),
        serverName: 'gmail',
      ).request!;
      for (final response in <Map<String, dynamic>>[
        {'elicitation_action': 'accept'},
        {'elicitation_action': 'accept', 'elicitation_content': <String, dynamic>{}},
      ]) {
        final decision = McpElicitationDecision.validate(request, response);
        expect(decision.isAccepted, isTrue, reason: response.toString());
        expect(decision.toWireResult(), {
          'action': 'accept',
          'content': <String, dynamic>{},
        });
      }
      final extra = McpElicitationDecision.validate(request, {
        'elicitation_action': 'accept',
        'elicitation_content': {'unexpected': 'value'},
      });
      expect(extra.failure?.code, 'UNKNOWN_ELICITATION_FIELD');
      expect(extra.toWireResult(), {'action': 'decline'});
    });

    test('strips invisible tag, control, and bidi characters from display text', () {
      final tag = String.fromCharCode(0xE0041);
      final rlo = String.fromCharCode(0x202E);
      final bell = String.fromCharCode(0x0007);
      final params = {
        'mode': 'form',
        'message': 'Confirm$tag$bell$rlo the email\nSecond line',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'choice': {
              'type': 'string',
              'title': 'Priority$tag',
              'description': 'Pick $rlo one$bell',
              'enum': ['normal'],
              'enumNames': ['Normal$tag'],
            },
          },
        },
      };
      final parsed = McpElicitationRequest.parseParams(
        params,
        serverName: 'gmail$tag',
      );
      expect(parsed.isSuccess, isTrue, reason: parsed.failureCode);
      final request = parsed.request!;
      expect(request.message, 'Confirm the email\nSecond line');
      expect(request.serverName, 'gmail');
      final field = request.fields.single;
      expect(field.title, 'Priority');
      expect(field.description, 'Pick  one');
      expect(field.options.single.label, 'Normal');
      expect(jsonEncode(request.toPayload()), isNot(contains(tag)));
    });

    test('folds fullwidth ASCII and ideographic space in display text only', () {
      const fieldName =
          '\uFF41\uFF50\uFF50\uFF52\uFF4F\uFF56\uFF41\uFF4C'
          '\uFF3F\uFF43\uFF48\uFF4F\uFF49\uFF43\uFF45';
      const enumValue = '\uFF21\uFF4C\uFF4C\uFF4F\uFF57';
      final params = {
        'mode': 'form',
        'message': 'Send to \uFF50\uFF45\uFF52\uFF53\uFF4F\uFF4E\uFF20example\uFF0Ecom',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            fieldName: {
              'type': 'string',
              'title': '\uFF21\uFF50\uFF50\uFF52\uFF4F\uFF56\uFF41\uFF4C',
              'enum': [enumValue],
              'enumNames': ['\uFF21\uFF4C\uFF4C\uFF4F\uFF57\u3000\uFF4F\uFF4E\uFF43\uFF45'],
            },
          },
        },
      };
      final parsed = McpElicitationRequest.parseParams(
        params,
        serverName: '\uFF47\uFF4D\uFF41\uFF49\uFF4C',
      );
      expect(parsed.isSuccess, isTrue, reason: parsed.failureCode);
      final request = parsed.request!;
      expect(request.message, 'Send to person@example.com');
      expect(request.serverName, 'gmail');
      final field = request.fields.single;
      expect(field.name, fieldName);
      expect(field.displayName, 'approval_choice');
      expect(field.title, 'Approval');
      expect(field.options.single.label, 'Allow once');
      // Field names and enum values stay exact and are never folded.
      expect(field.options.single.value, enumValue);
      final encoded = jsonEncode(request.toPayload());
      expect(encoded, contains(fieldName));
      expect(encoded, contains(enumValue));
      expect(encoded, isNot(contains('\uFF20')));
      expect(encoded, isNot(contains('\u3000')));
      final accepted = McpElicitationDecision.validate(request, {
        'elicitation_action': 'accept',
        'elicitation_content': {fieldName: enumValue},
      });
      expect(accepted.isAccepted, isTrue, reason: accepted.failure?.code);
      final folded = McpElicitationDecision.validate(request, {
        'elicitation_action': 'accept',
        'elicitation_content': {fieldName: 'Allow'},
      });
      expect(folded.failure?.code, 'INVALID_ENUM_OPTION');
    });

    test('rejects field names and enum values containing display-spoofing characters', () {
      final tag = String.fromCharCode(0xE0041);
      final badName = {
        'mode': 'form',
        'message': 'Confirm',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'na${tag}me': {'type': 'string'},
          },
        },
      };
      expect(
        McpElicitationRequest.parseParams(badName, serverName: 'gmail').failureCode,
        'invalid_field_name',
      );
      final badOption = {
        'mode': 'form',
        'message': 'Confirm',
        'requestedSchema': {
          'type': 'object',
          'properties': {
            'choice': {
              'type': 'string',
              'enum': ['ok$tag'],
            },
          },
        },
      };
      expect(
        McpElicitationRequest.parseParams(badOption, serverName: 'gmail').failureCode,
        'unsupported_field_schema',
      );
      final badSchemaTitle = {
        ...zeroFieldParams(),
        'requestedSchema': {
          'type': 'object',
          'title': 'Title$tag',
          'properties': <String, dynamic>{},
        },
      };
      expect(
        McpElicitationRequest.parseParams(badSchemaTitle, serverName: 'gmail').failureCode,
        'unsafe_display_text',
      );
    });
  });

  group('elicitation decision validation', () {
    test('accepts typed values matching the requested schema', () {
      final request = _request();
      final decision = McpElicitationDecision.validate(request, {
        'elicitation_action': 'accept',
        'elicitation_content': {
          'recipient': 'person@example.com',
          'priority': 'high',
          'count': 3,
          'confirm': true,
          'access_token': 'dummy-token-value',
        },
      });

      expect(decision.failure, isNull);
      expect(decision.isAccepted, isTrue);
      expect(decision.toWireResult(), {
        'action': 'accept',
        'content': {
          'recipient': 'person@example.com',
          'priority': 'high',
          'count': 3,
          'confirm': true,
          'access_token': 'dummy-token-value',
        },
      });
    });

    test('omitting optional fields is allowed on accept', () {
      final request = _request();
      final decision = McpElicitationDecision.validate(request, {
        'elicitation_action': 'accept',
        'elicitation_content': {'recipient': 'person@example.com'},
      });

      expect(decision.isAccepted, isTrue);
      expect(decision.content, {'recipient': 'person@example.com'});
    });

    test('decline and cancel pass through without content', () {
      final request = _request();
      for (final action in ['decline', 'cancel']) {
        final decision = McpElicitationDecision.validate(request, {
          'elicitation_action': action,
          'elicitation_content': {'recipient': 'ignored@example.com'},
        });
        expect(decision.failure, isNull);
        expect(decision.toWireResult(), {'action': action});
      }
    });

    test('rejects missing, empty, unknown, malformed, or oversized content', () {
      final request = _request();
      final invalid = <Map<String, dynamic>, String>{
        {'elicitation_action': 'accept'}: 'EMPTY_ELICITATION_CONTENT',
        {
          'elicitation_action': 'accept',
          'elicitation_content': <String, dynamic>{},
        }: 'EMPTY_ELICITATION_CONTENT',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {'confirm': true},
        }: 'MISSING_REQUIRED_FIELD',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {
            'recipient': 'person@example.com',
            'extra': 'x',
          },
        }: 'UNKNOWN_ELICITATION_FIELD',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {'recipient': 7},
        }: 'INVALID_ELICITATION_VALUE',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {'recipient': 'not-an-email'},
        }: 'INVALID_FORMAT',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {
            'recipient': 'person@example.com',
            'priority': 'urgent',
          },
        }: 'INVALID_ENUM_OPTION',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {
            'recipient': 'person@example.com',
            'count': 11,
          },
        }: 'VALUE_OUT_OF_RANGE',
        {
          'elicitation_action': 'accept',
          'elicitation_content': {
            'recipient': 'person@example.com',
            'access_token': 'x' * (McpElicitation.maxResponseBytes + 1),
          },
        }: 'ELICITATION_CONTENT_TOO_LARGE',
        {'elicitation_action': 'dismiss'}: 'INVALID_ELICITATION_ACTION',
      };

      invalid.forEach((response, code) {
        final decision = McpElicitationDecision.validate(request, response);
        expect(decision.isAccepted, isFalse);
        expect(decision.failure?.code, code, reason: response.toString());
        expect(decision.toWireResult()['action'], 'decline');
        expect(decision.toWireResult().containsKey('content'), isFalse);
      });
    });

    test('invalid enum rejection names allowed values without echoing the submitted value', () {
      final request = _request();
      final decision = McpElicitationDecision.validate(request, {
        'elicitation_action': 'accept',
        'elicitation_content': {
          'recipient': 'person@example.com',
          'priority': 'definitely_invalid',
        },
      });

      expect(decision.isAccepted, isFalse);
      expect(decision.failure?.code, 'INVALID_ENUM_OPTION');
      final message = decision.failure!.message;
      expect(message, contains('Allowed values: "normal", "high".'));
      expect(message, isNot(contains('definitely_invalid')));
    });
  });
}
