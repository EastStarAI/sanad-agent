import 'dart:convert';

/// Bounds and fail-closed parsing/validation for server-initiated MCP
/// `elicitation/create` requests (form mode only).
///
/// The daemon presents one bounded form to the client that owns the active
/// conversation. Anything this parser cannot render and validate safely is
/// declined instead of being forwarded or accepted with empty values.
abstract final class McpElicitation {
  static const toolName = 'mcp_elicitation';
  static const actionAccept = 'accept';
  static const actionDecline = 'decline';
  static const actionCancel = 'cancel';

  static const maxFields = 16;
  static const maxRequestBytes = 32 * 1024;
  static const maxResponseBytes = 64 * 1024;
  static const maxMessageLength = 4000;
  static const maxFieldNameLength = 128;
  static const maxTitleLength = 200;
  static const maxDescriptionLength = 1000;
  static const maxEnumOptions = 64;
  static const maxOptionLength = 160;
  static const maxValueLength = 8192;

  static Map<String, dynamic> declineResult() => const {'action': actionDecline};
  static Map<String, dynamic> cancelResult() => const {'action': actionCancel};
}

class McpElicitationParseResult {
  const McpElicitationParseResult._(this.request, this.failureCode);

  const McpElicitationParseResult.success(McpElicitationRequest request)
    : this._(request, null);

  const McpElicitationParseResult.failure(String code) : this._(null, code);

  final McpElicitationRequest? request;
  final String? failureCode;

  bool get isSuccess => request != null;
}

class McpElicitationOption {
  const McpElicitationOption({required this.value, required this.label});

  final String value;
  final String label;

  Map<String, dynamic> toJson() => {'value': value, 'label': label};

  static McpElicitationOption? fromJson(Object? raw) {
    if (raw is! Map) return null;
    final value = raw['value'];
    final label = raw['label'];
    if (value is! String ||
        value.length > McpElicitation.maxOptionLength ||
        label is! String ||
        label.length > McpElicitation.maxTitleLength) {
      return null;
    }
    return McpElicitationOption(value: value, label: label);
  }
}

class McpElicitationField {
  const McpElicitationField({
    required this.name,
    required this.type,
    required this.title,
    required this.description,
    required this.required,
    required this.masked,
    this.format,
    this.options = const [],
    this.minLength,
    this.maxLength,
    this.minimum,
    this.maximum,
  });

  final String name;
  final String type;
  final String title;
  final String description;
  final bool required;
  final bool masked;
  final String? format;
  final List<McpElicitationOption> options;
  final int? minLength;
  final int? maxLength;
  final num? minimum;
  final num? maximum;

  String get label => title.isEmpty ? name : title;

  Map<String, dynamic> toJson() => {
    'name': name,
    'type': type,
    'title': title,
    'description': description,
    'required': required,
    'masked': masked,
    if (format != null) 'format': format,
    if (options.isNotEmpty)
      'options': [for (final option in options) option.toJson()],
    if (minLength != null) 'min_length': minLength,
    if (maxLength != null) 'max_length': maxLength,
    if (minimum != null) 'minimum': minimum,
    if (maximum != null) 'maximum': maximum,
  };

  static McpElicitationField? fromNormalizedJson(Object? raw) {
    if (raw is! Map) return null;
    final name = raw['name'];
    final type = raw['type'];
    final title = raw['title'];
    final description = raw['description'];
    final required = raw['required'];
    final masked = raw['masked'];
    if (name is! String ||
        name.isEmpty ||
        name.length > McpElicitation.maxFieldNameLength ||
        !_allowedTypes.contains(type) ||
        title is! String ||
        title.length > McpElicitation.maxTitleLength ||
        description is! String ||
        description.length > McpElicitation.maxDescriptionLength ||
        required is! bool ||
        masked is! bool) {
      return null;
    }
    final format = raw['format'];
    if (format != null &&
        (format is! String || format.isEmpty || format.length > 64)) {
      return null;
    }
    final optionsRaw = raw['options'];
    final options = <McpElicitationOption>[];
    if (optionsRaw != null) {
      if (optionsRaw is! List ||
          optionsRaw.isEmpty ||
          optionsRaw.length > McpElicitation.maxEnumOptions ||
          type != 'string') {
        return null;
      }
      for (final item in optionsRaw) {
        final option = McpElicitationOption.fromJson(item);
        if (option == null) return null;
        if (options.any((existing) => existing.value == option.value)) {
          return null;
        }
        options.add(option);
      }
    }
    final minLength = _nullableInt(raw['min_length']);
    final maxLength = _nullableInt(raw['max_length']);
    final minimum = _nullableNum(raw['minimum']);
    final maximum = _nullableNum(raw['maximum']);
    if (raw.containsKey('min_length') && minLength == null) return null;
    if (raw.containsKey('max_length') && maxLength == null) return null;
    if (raw.containsKey('minimum') && minimum == null) return null;
    if (raw.containsKey('maximum') && maximum == null) return null;
    if (type != 'string' && (minLength != null || maxLength != null)) {
      return null;
    }
    if (type != 'number' &&
        type != 'integer' &&
        (minimum != null || maximum != null)) {
      return null;
    }
    if (minLength != null && minLength < 0) return null;
    if (maxLength != null && maxLength < 0) return null;
    if (minLength != null && maxLength != null && minLength > maxLength) {
      return null;
    }
    if (minimum != null && maximum != null && minimum > maximum) return null;
    return McpElicitationField(
      name: name,
      type: type as String,
      title: title,
      description: description,
      required: required,
      masked: masked,
      format: format as String?,
      options: List.unmodifiable(options),
      minLength: minLength,
      maxLength: maxLength,
      minimum: minimum,
      maximum: maximum,
    );
  }

  static int? _nullableInt(Object? raw) {
    if (raw == null) return null;
    if (raw is! int || raw > 1000000) return null;
    return raw;
  }

  static num? _nullableNum(Object? raw) {
    if (raw == null) return null;
    if (raw is! num || !raw.isFinite) return null;
    return raw;
  }
}

const _allowedTypes = {'string', 'number', 'integer', 'boolean'};

class McpElicitationRequest {
  const McpElicitationRequest({
    required this.serverName,
    required this.message,
    required this.fields,
  });

  final String serverName;
  final String message;
  final List<McpElicitationField> fields;

  /// Parses raw `elicitation/create` params. Returns a typed failure reason
  /// (never request content) when the request cannot be rendered safely.
  static McpElicitationParseResult parseParams(
    Map<String, dynamic> params, {
    required String serverName,
  }) {
    try {
      final encoded = jsonEncode(params);
      if (utf8.encode(encoded).length > McpElicitation.maxRequestBytes) {
        return const McpElicitationParseResult.failure('request_too_large');
      }
    } catch (_) {
      return const McpElicitationParseResult.failure('unencodable_request');
    }

    final mode = params['mode'] ?? 'form';
    if (mode != 'form') {
      return const McpElicitationParseResult.failure('unsupported_mode');
    }
    final message = params['message'];
    if (message is! String ||
        message.trim().isEmpty ||
        message.length > McpElicitation.maxMessageLength) {
      return const McpElicitationParseResult.failure('invalid_message');
    }
    final schema = params['requestedSchema'];
    if (schema is! Map) {
      return const McpElicitationParseResult.failure('invalid_schema');
    }
    const allowedRootKeys = {
      'type',
      'properties',
      'required',
      'additionalProperties',
      'title',
      'description',
      r'$schema',
    };
    for (final key in schema.keys) {
      if (!allowedRootKeys.contains(key)) {
        return const McpElicitationParseResult.failure('unsupported_schema');
      }
    }
    final schemaVersion = schema[r'$schema'];
    if (schemaVersion != null &&
        (schemaVersion is! String || !_isSupportedSchemaDialect(schemaVersion))) {
      return const McpElicitationParseResult.failure('unsupported_schema');
    }
    if (schema['type'] != 'object') {
      return const McpElicitationParseResult.failure('invalid_schema');
    }
    final title = schema['title'];
    final description = schema['description'];
    if ((title != null && title is! String) ||
        (description != null && description is! String) ||
        (title is String && title.length > McpElicitation.maxTitleLength) ||
        (description is String &&
            description.length > McpElicitation.maxDescriptionLength)) {
      return const McpElicitationParseResult.failure('invalid_schema');
    }
    final additionalProperties = schema['additionalProperties'];
    if (additionalProperties != null && additionalProperties is! bool) {
      return const McpElicitationParseResult.failure('unsupported_schema');
    }
    final properties = schema['properties'];
    if (properties is! Map ||
        properties.isEmpty ||
        properties.length > McpElicitation.maxFields) {
      return const McpElicitationParseResult.failure('invalid_properties');
    }
    final requiredRaw = schema['required'];
    final required = <String>{};
    if (requiredRaw != null) {
      if (requiredRaw is! List) {
        return const McpElicitationParseResult.failure('invalid_required');
      }
      for (final item in requiredRaw) {
        if (item is! String || !properties.containsKey(item)) {
          return const McpElicitationParseResult.failure('invalid_required');
        }
        required.add(item);
      }
    }

    final fields = <McpElicitationField>[];
    for (final entry in properties.entries) {
      final name = entry.key;
      if (name is! String ||
          name.isEmpty ||
          name.length > McpElicitation.maxFieldNameLength) {
        return const McpElicitationParseResult.failure('invalid_field_name');
      }
      final parsed = _parseField(
        name,
        entry.value,
        required: required.contains(name),
      );
      if (parsed == null) {
        return const McpElicitationParseResult.failure(
          'unsupported_field_schema',
        );
      }
      fields.add(parsed);
    }

    return McpElicitationParseResult.success(
      McpElicitationRequest(
        serverName: serverName,
        message: message.trim(),
        fields: List.unmodifiable(fields),
      ),
    );
  }

  static const _supportedSchemaDialects = {
    'http://json-schema.org/draft-04/schema',
    'http://json-schema.org/draft-06/schema',
    'http://json-schema.org/draft-07/schema',
    'https://json-schema.org/draft/2019-09/schema',
    'https://json-schema.org/draft/2020-12/schema',
  };

  static bool _isSupportedSchemaDialect(String value) {
    var normalized = value.endsWith('#')
        ? value.substring(0, value.length - 1)
        : value;
    normalized = normalized.replaceFirst(
      'https://json-schema.org/draft-0',
      'http://json-schema.org/draft-0',
    );
    return _supportedSchemaDialects.contains(normalized);
  }

  static McpElicitationField? _parseField(
    String name,
    Object? raw, {
    required bool required,
  }) {
    if (raw is! Map) return null;
    final type = raw['type'];
    if (type is! String || !_allowedTypes.contains(type)) return null;
    final allowedKeys = <String>{
      'type',
      'title',
      'description',
      'default',
      if (type == 'string') ...{
        'format',
        'minLength',
        'maxLength',
        'enum',
        'enumNames',
        'oneOf',
      },
      if (type == 'number' || type == 'integer') ...{
        'minimum',
        'maximum',
      },
    };
    for (final key in raw.keys) {
      if (!allowedKeys.contains(key)) return null;
    }
    final title = raw['title'];
    final description = raw['description'];
    if (title != null &&
        (title is! String || title.length > McpElicitation.maxTitleLength)) {
      return null;
    }
    if (description != null &&
        (description is! String ||
            description.length > McpElicitation.maxDescriptionLength)) {
      return null;
    }
    final format = raw['format'];
    if (format != null &&
        (format is! String || format.isEmpty || format.length > 64)) {
      return null;
    }
    final options = <McpElicitationOption>[];
    if (type == 'string') {
      final hasEnum = raw.containsKey('enum');
      final hasOneOf = raw.containsKey('oneOf');
      if (hasEnum && hasOneOf) return null;
      if (hasEnum) {
        final enumRaw = raw['enum'];
        if (enumRaw is! List ||
            enumRaw.isEmpty ||
            enumRaw.length > McpElicitation.maxEnumOptions) {
          return null;
        }
        final enumNames = raw['enumNames'];
        if (enumNames != null &&
            (enumNames is! List || enumNames.length != enumRaw.length)) {
          return null;
        }
        for (var i = 0; i < enumRaw.length; i++) {
          final value = enumRaw[i];
          if (value is! String ||
              value.length > McpElicitation.maxOptionLength) {
            return null;
          }
          String label = value;
          if (enumNames != null) {
            final candidate = enumNames[i];
            if (candidate is! String ||
                candidate.length > McpElicitation.maxTitleLength) {
              return null;
            }
            label = candidate;
          }
          if (options.any((existing) => existing.value == value)) return null;
          options.add(McpElicitationOption(value: value, label: label));
        }
      } else if (hasOneOf) {
        final oneOf = raw['oneOf'];
        if (oneOf is! List ||
            oneOf.isEmpty ||
            oneOf.length > McpElicitation.maxEnumOptions) {
          return null;
        }
        for (final item in oneOf) {
          if (item is! Map || item.length > 2) return null;
          final value = item['const'];
          if (value is! String ||
              value.length > McpElicitation.maxOptionLength) {
            return null;
          }
          final labelRaw = item['title'];
          if (labelRaw != null &&
              (labelRaw is! String ||
                  labelRaw.length > McpElicitation.maxTitleLength)) {
            return null;
          }
          for (final key in item.keys) {
            if (key != 'const' && key != 'title') return null;
          }
          if (options.any((existing) => existing.value == value)) return null;
          options.add(
            McpElicitationOption(
              value: value,
              label: (labelRaw as String?) ?? value,
            ),
          );
        }
      }
    }
    int? minLength;
    if (raw.containsKey('minLength')) {
      final value = raw['minLength'];
      if (value is! int || value < 0 || value > McpElicitation.maxValueLength) {
        return null;
      }
      minLength = value;
    }
    int? maxLength;
    if (raw.containsKey('maxLength')) {
      final value = raw['maxLength'];
      if (value is! int || value < 0 || value > 1000000) return null;
      maxLength = value;
    }
    num? minimum;
    if (raw.containsKey('minimum')) {
      final value = raw['minimum'];
      if (value is! num || !value.isFinite) return null;
      minimum = value;
    }
    num? maximum;
    if (raw.containsKey('maximum')) {
      final value = raw['maximum'];
      if (value is! num || !value.isFinite) return null;
      maximum = value;
    }
    if (minLength != null && maxLength != null && minLength > maxLength) {
      return null;
    }
    if (minimum != null && maximum != null && minimum > maximum) {
      return null;
    }
    final masked = looksSecret(name, format as String?);
    if (raw.containsKey('default')) {
      final ok = _validPrimitive(raw['default'], type, options);
      if (!ok) return null;
    }
    return McpElicitationField(
      name: name,
      type: type,
      title: (title as String?)?.trim() ?? '',
      description: (description as String?)?.trim() ?? '',
      required: required,
      masked: masked,
      format: format,
      options: List.unmodifiable(options),
      minLength: minLength,
      maxLength: maxLength,
      minimum: minimum,
      maximum: maximum,
    );
  }

  static bool _validPrimitive(
    Object? value,
    String type,
    List<McpElicitationOption> options,
  ) {
    switch (type) {
      case 'string':
        if (value is! String || value.length > McpElicitation.maxValueLength) {
          return false;
        }
        if (options.isNotEmpty &&
            !options.any((option) => option.value == value)) {
          return false;
        }
        return true;
      case 'boolean':
        return value is bool;
      case 'integer':
        return value is int;
      case 'number':
        return value is num && value.isFinite;
    }
    return false;
  }

  static bool looksSecret(String name, String? format) {
    final normalizedFormat = format?.toLowerCase() ?? '';
    if (normalizedFormat.contains('password') ||
        normalizedFormat.contains('secret') ||
        normalizedFormat.contains('token')) {
      return true;
    }
    final normalizedName = name.toLowerCase();
    for (final marker in const [
      'password',
      'passwd',
      'passcode',
      'secret',
      'token',
      'apikey',
      'api_key',
      'credential',
      'private_key',
      'privatekey',
      'authorization',
    ]) {
      if (normalizedName.contains(marker)) return true;
    }
    return false;
  }

  Map<String, dynamic> toPayload({String? workspaceId}) => {
    'tool_name': McpElicitation.toolName,
    'permission_class': 'mcp_elicitation',
    'scope': 'once',
    if (workspaceId != null && workspaceId.isNotEmpty)
      'workspace_id': workspaceId,
    'server_name': serverName,
    'elicitation': {
      'server_name': serverName,
      'message': message,
      'fields': [for (final field in fields) field.toJson()],
    },
  };

  /// Rebuilds the validated request carried by the internal request payload.
  static McpElicitationRequest? fromPayload(Map<String, dynamic> payload) {
    final elicitation = payload['elicitation'];
    if (elicitation is! Map) return null;
    final serverName = elicitation['server_name'];
    final message = elicitation['message'];
    final fieldsRaw = elicitation['fields'];
    if (serverName is! String ||
        message is! String ||
        fieldsRaw is! List ||
        fieldsRaw.isEmpty ||
        fieldsRaw.length > McpElicitation.maxFields) {
      return null;
    }
    final fields = <McpElicitationField>[];
    for (final raw in fieldsRaw) {
      final field = McpElicitationField.fromNormalizedJson(raw);
      if (field == null) return null;
      if (fields.any((existing) => existing.name == field.name)) return null;
      fields.add(field);
    }
    return McpElicitationRequest(
      serverName: serverName,
      message: message,
      fields: List.unmodifiable(fields),
    );
  }
}

class McpElicitationDecisionFailure {
  const McpElicitationDecisionFailure(this.code, this.message);

  final String code;
  final String message;
}

class McpElicitationDecision {
  const McpElicitationDecision._({
    required this.action,
    this.content,
    this.failure,
  });

  final String action;
  final Map<String, dynamic>? content;
  final McpElicitationDecisionFailure? failure;

  bool get isAccepted => failure == null && action == McpElicitation.actionAccept;

  Map<String, dynamic> toWireResult() => {
    'action': action,
    if (content != null) 'content': content,
  };

  static McpElicitationDecision validate(
    McpElicitationRequest request,
    Map<String, dynamic> response,
  ) {
    final actionRaw = response['elicitation_action'];
    if (actionRaw is! String ||
        !const {
          McpElicitation.actionAccept,
          McpElicitation.actionDecline,
          McpElicitation.actionCancel,
        }.contains(actionRaw)) {
      return const McpElicitationDecision._(
        action: McpElicitation.actionDecline,
        failure: McpElicitationDecisionFailure(
          'INVALID_ELICITATION_ACTION',
          'The elicitation response needs an accept, decline, or cancel action.',
        ),
      );
    }
    if (actionRaw != McpElicitation.actionAccept) {
      return McpElicitationDecision._(action: actionRaw);
    }
    final contentRaw = response['elicitation_content'];
    if (contentRaw is! Map || contentRaw.isEmpty) {
      return const McpElicitationDecision._(
        action: McpElicitation.actionDecline,
        failure: McpElicitationDecisionFailure(
          'EMPTY_ELICITATION_CONTENT',
          'An accepted elicitation needs submitted values.',
        ),
      );
    }
    final content = Map<String, dynamic>.from(contentRaw);
    try {
      final encoded = jsonEncode(content);
      if (utf8.encode(encoded).length > McpElicitation.maxResponseBytes) {
        return const McpElicitationDecision._(
          action: McpElicitation.actionDecline,
          failure: McpElicitationDecisionFailure(
            'ELICITATION_CONTENT_TOO_LARGE',
            'The submitted values are too large.',
          ),
        );
      }
    } catch (_) {
      return const McpElicitationDecision._(
        action: McpElicitation.actionDecline,
        failure: McpElicitationDecisionFailure(
          'INVALID_ELICITATION_CONTENT',
          'The submitted values cannot be encoded.',
        ),
      );
    }
    final fieldsByName = {
      for (final field in request.fields) field.name: field,
    };
    for (final key in content.keys) {
      if (!fieldsByName.containsKey(key)) {
        return const McpElicitationDecision._(
          action: McpElicitation.actionDecline,
          failure: McpElicitationDecisionFailure(
            'UNKNOWN_ELICITATION_FIELD',
            'The submitted values include a field that was not requested.',
          ),
        );
      }
    }
    final normalized = <String, dynamic>{};
    for (final field in request.fields) {
      final present = content.containsKey(field.name);
      if (!present) {
        if (field.required) {
          return McpElicitationDecision._(
            action: McpElicitation.actionDecline,
            failure: McpElicitationDecisionFailure(
              'MISSING_REQUIRED_FIELD',
              'The required field "${field.name}" was not submitted.',
            ),
          );
        }
        continue;
      }
      final value = content[field.name];
      final failure = _validateValue(field, value);
      if (failure != null) {
        return McpElicitationDecision._(
          action: McpElicitation.actionDecline,
          failure: McpElicitationDecisionFailure(
            failure,
            'The submitted value for "${field.name}" does not match the requested schema.',
          ),
        );
      }
      normalized[field.name] = value is num && field.type == 'integer'
          ? value.toInt()
          : value;
    }
    if (normalized.isEmpty) {
      return const McpElicitationDecision._(
        action: McpElicitation.actionDecline,
        failure: McpElicitationDecisionFailure(
          'EMPTY_ELICITATION_CONTENT',
          'An accepted elicitation needs submitted values.',
        ),
      );
    }
    return McpElicitationDecision._(
      action: McpElicitation.actionAccept,
      content: Map.unmodifiable(normalized),
    );
  }

  static String? _validateValue(McpElicitationField field, Object? value) {
    switch (field.type) {
      case 'string':
        if (value is! String) return 'INVALID_ELICITATION_VALUE';
        if (value.runes.length > McpElicitation.maxValueLength) {
          return 'ELICITATION_VALUE_TOO_LARGE';
        }
        if (field.required && value.isEmpty) {
          return 'EMPTY_REQUIRED_FIELD';
        }
        final length = value.runes.length;
        if (field.minLength != null && length < field.minLength!) {
          return 'VALUE_TOO_SHORT';
        }
        if (field.maxLength != null && length > field.maxLength!) {
          return 'VALUE_TOO_LONG';
        }
        if (field.options.isNotEmpty &&
            !field.options.any((option) => option.value == value)) {
          return 'INVALID_ENUM_OPTION';
        }
        if (field.format != null &&
            !_matchesFormat(field.format!, value)) {
          return 'INVALID_FORMAT';
        }
        return null;
      case 'boolean':
        return value is bool ? null : 'INVALID_ELICITATION_VALUE';
      case 'integer':
        if (value is! int) return 'INVALID_ELICITATION_VALUE';
        if (field.minimum != null && value < field.minimum!) {
          return 'VALUE_OUT_OF_RANGE';
        }
        if (field.maximum != null && value > field.maximum!) {
          return 'VALUE_OUT_OF_RANGE';
        }
        return null;
      case 'number':
        if (value is! num || !value.isFinite) {
          return 'INVALID_ELICITATION_VALUE';
        }
        if (field.minimum != null && value < field.minimum!) {
          return 'VALUE_OUT_OF_RANGE';
        }
        if (field.maximum != null && value > field.maximum!) {
          return 'VALUE_OUT_OF_RANGE';
        }
        return null;
    }
    return 'INVALID_ELICITATION_VALUE';
  }

  static bool _matchesFormat(String format, String value) {
    switch (format.toLowerCase()) {
      case 'email':
        return _isEmail(value);
      case 'uri':
        return _isUri(value);
      case 'date':
        return _isDate(value);
      case 'date-time':
        return _isDateTime(value);
      default:
        return true;
    }
  }

  static final _dateRe = RegExp(r'^([0-9]{4})-([0-9]{2})-([0-9]{2})$');

  static bool _isDate(String value) {
    final m = _dateRe.firstMatch(value);
    if (m == null) return false;
    final year = int.parse(m[1]!);
    final month = int.parse(m[2]!);
    final day = int.parse(m[3]!);
    if (month < 1 || month > 12 || day < 1) return false;
    final leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0;
    const days = [31, 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31];
    return day <= (month == 2 && leap ? 29 : days[month - 1]);
  }

  static final _dateTimeRe = RegExp(
    r'^([0-9]{4}-[0-9]{2}-[0-9]{2})[Tt]([0-9]{2}):([0-9]{2}):([0-9]{2})(\.[0-9]+)?'
    r'([Zz]|([+-])([0-9]{2}):([0-9]{2}))$',
  );

  static bool _isDateTime(String value) {
    final m = _dateTimeRe.firstMatch(value);
    if (m == null || !_isDate(m[1]!)) return false;
    final hour = int.parse(m[2]!);
    final minute = int.parse(m[3]!);
    final second = int.parse(m[4]!);
    if (hour > 23 || minute > 59 || second > 60) return false;
    var offset = 0;
    if (m[7] != null) {
      final offHour = int.parse(m[8]!);
      final offMinute = int.parse(m[9]!);
      if (offHour > 23 || offMinute > 59) return false;
      offset = (m[7] == '-' ? -1 : 1) * (offHour * 60 + offMinute);
    }
    if (second == 60) {
      final utcMinute =
          ((hour * 60 + minute - offset) % 1440 + 1440) % 1440;
      if (utcMinute != 23 * 60 + 59) return false;
    }
    return true;
  }

  static final _atext = RegExp(r"^[A-Za-z0-9!#$%&'*+/=?^_`{|}~-]+$");
  static final _label = RegExp(r'^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?$');

  static bool _isEmail(String value) {
    String local;
    int at;
    if (value.startsWith('"')) {
      var i = 1;
      for (; i < value.length; i++) {
        final c = value.codeUnitAt(i);
        if (c == 0x5c) {
          if (++i >= value.length) return false;
          final q = value.codeUnitAt(i);
          if (q < 32 || q > 126) return false;
        } else if (c == 0x22) {
          break;
        } else if (c < 32 || c > 126) {
          return false;
        }
      }
      if (i >= value.length) return false;
      at = i + 1;
      if (at >= value.length || value[at] != '@') return false;
      local = value.substring(0, at);
    } else {
      at = value.indexOf('@');
      if (at <= 0) return false;
      local = value.substring(0, at);
      if (!local.split('.').every(_atext.hasMatch)) return false;
    }
    final domain = value.substring(at + 1);
    if (local.isEmpty || domain.isEmpty) return false;
    if (domain.startsWith('[')) {
      if (!domain.endsWith(']')) return false;
      final literal = domain.substring(1, domain.length - 1);
      if (literal.toLowerCase().startsWith('ipv6:')) {
        return _isIPv6(literal.substring(5));
      }
      return _ipv4Re.hasMatch(literal);
    }
    return domain.split('.').every(_label.hasMatch);
  }

  static final _ipv4Re = RegExp(
    r'^(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])(\.(25[0-5]|2[0-4][0-9]|1[0-9]{2}|[1-9]?[0-9])){3}$',
  );
  static final _hex16 = RegExp(r'^[0-9A-Fa-f]{1,4}$');

  static bool _isIPv6(String s) {
    if (s.isEmpty) return false;
    var groups = 8;
    var text = s;
    final lastColon = text.lastIndexOf(':');
    if (lastColon >= 0 && text.substring(lastColon + 1).contains('.')) {
      if (!_ipv4Re.hasMatch(text.substring(lastColon + 1))) return false;
      groups = 6;
      text = text.substring(0, lastColon + 1);
      if (text.endsWith(':') && !text.endsWith('::')) {
        text = text.substring(0, text.length - 1);
      }
    }
    final halves = text.split('::');
    if (halves.length > 2) return false;
    List<String> parts(String h) => h.isEmpty ? const [] : h.split(':');
    final head = parts(halves[0]);
    final tail = halves.length == 2 ? parts(halves[1]) : const <String>[];
    if (![...head, ...tail].every(_hex16.hasMatch)) return false;
    final count = head.length + tail.length;
    return halves.length == 2 ? count < groups : count == groups;
  }

  static final _scheme = RegExp(r'^[A-Za-z][A-Za-z0-9+.-]*$');
  static final _uriChars = RegExp(
    r"^[A-Za-z0-9\-._~:/?#\[\]@!$&'()*+,;=%]*$",
  );
  static final _pct = RegExp(r'%(?![0-9A-Fa-f]{2})');
  static final _regName = RegExp(r"^[A-Za-z0-9\-._~!$&'()*+,;=%]*$");

  static bool _isUri(String value) {
    if (!_uriChars.hasMatch(value) || _pct.hasMatch(value)) return false;
    final colon = value.indexOf(':');
    if (colon <= 0 || !_scheme.hasMatch(value.substring(0, colon))) {
      return false;
    }
    var rest = value.substring(colon + 1);
    final hash = rest.indexOf('#');
    final fragment = hash >= 0 ? rest.substring(hash + 1) : '';
    if (hash >= 0) rest = rest.substring(0, hash);
    if (fragment.contains('#') ||
        fragment.contains('[') ||
        fragment.contains(']')) {
      return false;
    }
    if (rest.startsWith('//')) {
      final authorityEnd = rest.indexOf(RegExp(r'[/?]'), 2);
      final authority = authorityEnd < 0
          ? rest.substring(2)
          : rest.substring(2, authorityEnd);
      rest = authorityEnd < 0 ? '' : rest.substring(authorityEnd);
      if (!_isAuthority(authority)) return false;
    }
    return !rest.contains('[') && !rest.contains(']');
  }

  static bool _isAuthority(String authority) {
    var hostPort = authority;
    final at = authority.lastIndexOf('@');
    if (at >= 0) {
      final userinfo = authority.substring(0, at);
      if (userinfo.contains('[') ||
          userinfo.contains(']') ||
          userinfo.contains('@')) {
        return false;
      }
      hostPort = authority.substring(at + 1);
    }
    String host;
    String? port;
    if (hostPort.startsWith('[')) {
      final close = hostPort.indexOf(']');
      if (close < 0) return false;
      host = hostPort.substring(1, close);
      final after = hostPort.substring(close + 1);
      if (after.isNotEmpty) {
        if (!after.startsWith(':')) return false;
        port = after.substring(1);
      }
      final ipvFuture = RegExp(
        r"^[vV][0-9A-Fa-f]+\.[A-Za-z0-9\-._~!$&'()*+,;=:]+$",
      );
      if (!_isIPv6(host) && !ipvFuture.hasMatch(host)) return false;
    } else {
      final c = hostPort.lastIndexOf(':');
      host = c >= 0 ? hostPort.substring(0, c) : hostPort;
      if (c >= 0) port = hostPort.substring(c + 1);
      if (!_regName.hasMatch(host)) return false;
    }
    return port == null || RegExp(r'^[0-9]*$').hasMatch(port);
  }
}
