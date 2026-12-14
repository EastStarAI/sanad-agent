import 'package:sanad_agent/capabilities/mcp/mcp_elicitation.dart';

/// Prompt input required to render one MCP elicitation in a terminal.
abstract interface class CliElicitationInput {
  /// Whether an interactive terminal is attached. Non-interactive callers must
  /// leave the request pending instead of guessing an answer.
  bool get isInteractive;

  /// Reads one line. When [secret] is true the terminal must not echo the
  /// typed characters and the value must never be written to output.
  Future<String?> readLine({required String prompt, required bool secret});

  /// Presents a bounded option choice. Returns the zero-based selected index,
  /// or a negative value when the input cannot be read.
  Future<int> selectOption({
    required String title,
    required List<String> options,
    int defaultIndex = 0,
    Map<String, int>? shortcutMap,
  });
}

/// The action and (for accept) validated content returned by a terminal
/// elicitation prompt.
class CliElicitationResponse {
  const CliElicitationResponse({required this.action, this.content});

  final String action;
  final Map<String, dynamic>? content;

  bool get isAccepted => action == McpElicitation.actionAccept;

  static const CliElicitationResponse declined = CliElicitationResponse(
    action: McpElicitation.actionDecline,
  );
  static const CliElicitationResponse cancelled = CliElicitationResponse(
    action: McpElicitation.actionCancel,
  );
  static const CliElicitationResponse acceptedEmpty = CliElicitationResponse(
    action: McpElicitation.actionAccept,
    content: <String, dynamic>{},
  );
}

/// Outcome of validating one raw field line against the normalized schema.
class CliElicitationFieldParseResult {
  const CliElicitationFieldParseResult._({
    required this.include,
    this.value,
    this.error,
  });

  const CliElicitationFieldParseResult.include(Object? value)
    : this._(include: true, value: value);

  const CliElicitationFieldParseResult.skip()
    : this._(include: false);

  const CliElicitationFieldParseResult.invalid(String error)
    : this._(include: false, error: error);

  final bool include;
  final Object? value;
  final String? error;

  bool get isValid => error == null;
}

/// Pure field parsing and validation shared by every terminal surface.
abstract final class CliElicitationFieldParser {
  static CliElicitationFieldParseResult parse(
    McpElicitationField field,
    String raw,
  ) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) {
      if (field.required) {
        return const CliElicitationFieldParseResult.invalid(
          'a value is required',
        );
      }
      return const CliElicitationFieldParseResult.skip();
    }

    Object? value;
    switch (field.type) {
      case 'boolean':
        final normalized = trimmed.toLowerCase();
        if (normalized == 'y' ||
            normalized == 'yes' ||
            normalized == 'true' ||
            normalized == '1') {
          value = true;
        } else if (normalized == 'n' ||
            normalized == 'no' ||
            normalized == 'false' ||
            normalized == '0') {
          value = false;
        } else {
          return const CliElicitationFieldParseResult.invalid(
            'enter y or n',
          );
        }
      case 'integer':
        value = int.tryParse(trimmed);
        if (value == null) {
          return const CliElicitationFieldParseResult.invalid(
            'enter a whole number',
          );
        }
      case 'number':
        final parsed = num.tryParse(trimmed);
        if (parsed == null || !parsed.isFinite) {
          return const CliElicitationFieldParseResult.invalid('enter a number');
        }
        value = parsed;
      case 'string':
        if (field.options.isNotEmpty) {
          final index = int.tryParse(trimmed);
          if (index != null &&
              index >= 1 &&
              index <= field.options.length) {
            value = field.options[index - 1].value;
          } else {
            final lower = trimmed.toLowerCase();
            String? matched;
            for (final option in field.options) {
              if (option.value == trimmed ||
                  option.value.toLowerCase() == lower ||
                  option.label.toLowerCase() == lower) {
                matched = option.value;
                break;
              }
            }
            if (matched == null) {
              return const CliElicitationFieldParseResult.invalid(
                'choose one of the listed options',
              );
            }
            value = matched;
          }
        } else {
          value = raw;
        }
      default:
        return const CliElicitationFieldParseResult.invalid('invalid value');
    }

    final failure = McpElicitationDecision.validateFieldValue(field, value);
    if (failure != null) {
      return CliElicitationFieldParseResult.invalid(
        _friendlyValidationError(failure),
      );
    }
    return CliElicitationFieldParseResult.include(value);
  }

  static String _friendlyValidationError(String code) {
    switch (code) {
      case 'EMPTY_REQUIRED_FIELD':
        return 'a value is required';
      case 'INVALID_ENUM_OPTION':
        return 'choose one of the listed options';
      case 'INVALID_FORMAT':
        return 'value does not match the required format';
      case 'VALUE_TOO_SHORT':
        return 'value is too short';
      case 'VALUE_TOO_LONG':
      case 'ELICITATION_VALUE_TOO_LARGE':
        return 'value is too long';
      case 'VALUE_OUT_OF_RANGE':
        return 'value is outside the allowed range';
      default:
        return 'invalid value';
    }
  }
}

/// A clear, value-free notice for a pending elicitation that cannot be
/// answered on the current surface.
String cliElicitationPendingNotice({
  required String requestId,
  required String connector,
  required String sessionId,
}) {
  final cleaned = McpElicitation.sanitizeDisplayText(connector.trim());
  final name = cleaned.isEmpty ? 'unknown connector' : cleaned;
  return 'Notice: Elicitation request $requestId from connector "$name" is '
      'pending for session $sessionId. Answer from a Sanad Client or with: '
      'sanad session permission $sessionId -r $requestId '
      '--elicitation-action accept|decline|cancel '
      "[--elicitation-content '<json>']";
}

/// Renders a bounded MCP elicitation form in a plain English terminal.
abstract final class CliElicitationPrompt {
  static Future<CliElicitationResponse> prompt({
    required McpElicitationRequest request,
    required CliElicitationInput input,
    required StringSink output,
  }) async {
    if (!input.isInteractive) {
      output.writeln(
        'Elicitation input is unavailable: no interactive terminal.',
      );
      return CliElicitationResponse.declined;
    }

    final connector = request.serverName.trim();
    output.writeln();
    if (connector.isEmpty) {
      output.writeln('MCP elicitation:');
    } else {
      output.writeln('MCP elicitation from $connector:');
    }
    output.writeln(request.message);

    if (request.fields.isEmpty) {
      return _promptConfirmation(input, output);
    }
    return _promptFields(request, input, output);
  }

  static Future<CliElicitationResponse> _promptConfirmation(
    CliElicitationInput input,
    StringSink output,
  ) async {
    final choice = await input.selectOption(
      title: 'Accept this confirmation?',
      options: const ['Yes', 'No', 'Cancel'],
      defaultIndex: 1,
      shortcutMap: const {
        'y': 0,
        'yes': 0,
        '1': 0,
        'n': 1,
        'no': 1,
        '2': 1,
        'c': 2,
        'cancel': 2,
        '3': 2,
      },
    );
    if (choice == 0) {
      output.writeln('Elicitation accepted.');
      return CliElicitationResponse.acceptedEmpty;
    }
    if (choice == 2) {
      output.writeln('Elicitation cancelled.');
      return CliElicitationResponse.cancelled;
    }
    output.writeln('Elicitation declined.');
    return CliElicitationResponse.declined;
  }

  static Future<CliElicitationResponse> _promptFields(
    McpElicitationRequest request,
    CliElicitationInput input,
    StringSink output,
  ) async {
    output.writeln();
    output.writeln(
      'Enter a value for each field. Type "decline" or "cancel" to stop.',
    );
    final values = <String, dynamic>{};
    for (final field in request.fields) {
      _renderField(output, field);
      while (true) {
        final raw = await input.readLine(
          prompt: _fieldPrompt(field),
          secret: field.masked,
        );
        if (raw == null) {
          output.writeln();
          output.writeln('Elicitation declined.');
          return CliElicitationResponse.declined;
        }
        final control = _controlAction(raw);
        if (control != null) {
          output.writeln('Elicitation ${control.action}.');
          return control;
        }
        final parsed = CliElicitationFieldParser.parse(field, raw);
        if (!parsed.isValid) {
          output.writeln(
            'Invalid value for ${field.label}: ${parsed.error}.',
          );
          continue;
        }
        if (parsed.include) {
          values[field.name] = parsed.value;
        }
        break;
      }
    }

    final decision = McpElicitationDecision.validate(request, {
      'elicitation_action': McpElicitation.actionAccept,
      'elicitation_content': values,
    });
    if (!decision.isAccepted) {
      output.writeln('Elicitation declined.');
      return CliElicitationResponse.declined;
    }
    output.writeln('Elicitation accepted.');
    return CliElicitationResponse(
      action: McpElicitation.actionAccept,
      content: decision.content ?? const <String, dynamic>{},
    );
  }

  static void _renderField(StringSink output, McpElicitationField field) {
    final typeLabel = field.type == 'string' && field.options.isNotEmpty
        ? 'enum'
        : field.type;
    final markers = <String>[
      typeLabel,
      field.required ? 'required' : 'optional',
      if (field.masked) 'hidden input',
    ];
    output.writeln();
    output.writeln('${field.label} (${markers.join(', ')})');
    if (field.displayName != field.label) {
      output.writeln('  key: ${field.displayName}');
    }
    if (field.description.isNotEmpty) {
      output.writeln('  ${field.description}');
    }
    if (field.options.isNotEmpty) {
      for (var index = 0; index < field.options.length; index++) {
        final option = field.options[index];
        final label = option.label == option.value
            ? option.label
            : '${option.label} (${option.value})';
        output.writeln('  [${index + 1}] $label');
      }
    }
    if (field.masked) {
      output.writeln('  Input is hidden and will not be echoed.');
    }
  }

  static String _fieldPrompt(McpElicitationField field) {
    final optionalHint = field.required ? '' : ' (optional, Enter to skip)';
    if (field.type == 'boolean') {
      return '${field.label}$optionalHint [y/n] > ';
    }
    if (field.options.isNotEmpty) {
      return '${field.label}$optionalHint [1-${field.options.length}] > ';
    }
    return '${field.label}$optionalHint > ';
  }

  static CliElicitationResponse? _controlAction(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'decline':
      case ':decline':
      case ':d':
        return CliElicitationResponse.declined;
      case 'cancel':
      case ':cancel':
      case ':c':
        return CliElicitationResponse.cancelled;
      default:
        return null;
    }
  }
}
