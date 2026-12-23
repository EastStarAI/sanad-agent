import 'dart:convert';

import 'mcp_elicitation_formats.dart';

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

  /// The MCP result for a zero-field form accepted without values.
  static Map<String, dynamic> acceptEmptyResult() => const {
    'action': actionAccept,
    'content': <String, dynamic>{},
  };

  /// Whether [value] contains a control, bidi, or Unicode tag character that
  /// could render invisibly or reorder visible text in the confirmation card.
  static bool hasUnsafeDisplayText(String value) {
    for (final rune in value.runes) {
      if (_isUnsafeDisplayRune(rune)) return true;
    }
    return false;
  }

  /// Strips display-spoofing characters from server-supplied text while
  /// keeping ordinary whitespace, newlines, and tabs. Fullwidth ASCII forms
  /// are folded to their ordinary counterparts so an address using U+FF20
  /// FULLWIDTH COMMERCIAL AT still reads with an ordinary `@`.
  static String sanitizeDisplayText(String value) {
    var normalized = value;
    if (normalized.contains('\r')) {
      normalized = normalized.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    }
    final needsFold = _containsFullwidthAscii(normalized);
    if (!needsFold && !hasUnsafeDisplayText(normalized)) return normalized;
    final buffer = StringBuffer();
    for (final rune in normalized.runes) {
      if (_isUnsafeDisplayRune(rune)) continue;
      buffer.writeCharCode(_foldFullwidthAscii(rune));
    }
    return buffer.toString();
  }

  static bool _containsFullwidthAscii(String value) {
    for (final rune in value.runes) {
      if ((rune >= 0xFF01 && rune <= 0xFF5E) || rune == 0x3000) return true;
    }
    return false;
  }

  static int _foldFullwidthAscii(int rune) {
    if (rune >= 0xFF01 && rune <= 0xFF5E) return rune - 0xFEE0;
    if (rune == 0x3000) return 0x20;
    return rune;
  }

  static bool _isUnsafeDisplayRune(int rune) {
    if (rune == 0x0A || rune == 0x09) return false;
    if (rune <= 0x1F || (rune >= 0x7F && rune <= 0x9F)) return true;
    if (rune >= 0xE0000 && rune <= 0xE007F) return true;
    if (rune >= 0x202A && rune <= 0x202E) return true;
    if (rune >= 0x2066 && rune <= 0x2069) return true;
    if (rune == 0x200E || rune == 0x200F || rune == 0x061C) return true;
    if (rune == 0x200B || rune == 0x2060 || rune == 0xFEFF) return true;
    if (rune == 0x2028 || rune == 0x2029) return true;
    return false;
  }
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
        McpElicitation.hasUnsafeDisplayText(value) ||
        label is! String ||
        label.length > McpElicitation.maxTitleLength) {
      return null;
    }
    final safeLabel = McpElicitation.sanitizeDisplayText(label);
    return McpElicitationOption(
      value: value,
      label: safeLabel.trim().isEmpty ? value : safeLabel,
    );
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

  /// Display-safe fallback name; the wire [name] remains the schema key.
  String get displayName => McpElicitation.sanitizeDisplayText(name);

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
        McpElicitation.hasUnsafeDisplayText(name) ||
        !_allowedTypes.contains(type) ||
        title is! String ||
        title.length > McpElicitation.maxTitleLength ||
        description is! String ||
        description.length > McpElicitation.maxDescriptionLength ||
        required is! bool ||
        masked is! bool) {
      return null;
    }
    final safeTitle = McpElicitation.sanitizeDisplayText(title).trim();
    final safeDescription = McpElicitation.sanitizeDisplayText(
      description,
    ).trim();
    final format = raw['format'];
    if (format != null &&
        (format is! String ||
            format.isEmpty ||
            format.length > 64 ||
            McpElicitation.hasUnsafeDisplayText(format))) {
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
      title: safeTitle,
      description: safeDescription,
      required: required,
      masked:
          masked ||
          McpElicitationRequest.looksSecret(
            name,
            format as String?,
            title: safeTitle,
          ),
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
    final rawMessage = params['message'];
    if (rawMessage is! String ||
        rawMessage.trim().isEmpty ||
        rawMessage.length > McpElicitation.maxMessageLength) {
      return const McpElicitationParseResult.failure('invalid_message');
    }
    final message = McpElicitation.sanitizeDisplayText(rawMessage).trim();
    if (message.isEmpty || message.length > McpElicitation.maxMessageLength) {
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
    if ((title is String && McpElicitation.hasUnsafeDisplayText(title)) ||
        (description is String &&
            McpElicitation.hasUnsafeDisplayText(description))) {
      return const McpElicitationParseResult.failure('unsafe_display_text');
    }
    final additionalProperties = schema['additionalProperties'];
    if (additionalProperties != null && additionalProperties is! bool) {
      return const McpElicitationParseResult.failure('unsupported_schema');
    }
    final properties = schema['properties'];
    if (properties is! Map || properties.length > McpElicitation.maxFields) {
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
          name.length > McpElicitation.maxFieldNameLength ||
          McpElicitation.hasUnsafeDisplayText(name)) {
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
        serverName: McpElicitation.sanitizeDisplayText(serverName),
        message: message,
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
    final safeTitle = title is String
        ? McpElicitation.sanitizeDisplayText(title).trim()
        : '';
    final safeDescription = description is String
        ? McpElicitation.sanitizeDisplayText(description).trim()
        : '';
    final format = raw['format'];
    if (format != null &&
        (format is! String ||
            format.isEmpty ||
            format.length > 64 ||
            McpElicitation.hasUnsafeDisplayText(format))) {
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
              value.length > McpElicitation.maxOptionLength ||
              McpElicitation.hasUnsafeDisplayText(value)) {
            return null;
          }
          String label = value;
          if (enumNames != null) {
            final candidate = enumNames[i];
            if (candidate is! String ||
                candidate.length > McpElicitation.maxTitleLength) {
              return null;
            }
            label = McpElicitation.sanitizeDisplayText(candidate);
            if (label.trim().isEmpty) label = value;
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
              value.length > McpElicitation.maxOptionLength ||
              McpElicitation.hasUnsafeDisplayText(value)) {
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
          final label = labelRaw is String
              ? McpElicitation.sanitizeDisplayText(labelRaw)
              : '';
          options.add(
            McpElicitationOption(
              value: value,
              label: label.trim().isEmpty ? value : label,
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
    final masked = looksSecret(
      name,
      format as String?,
      title: safeTitle,
    );
    if (raw.containsKey('default')) {
      final ok = _validPrimitive(raw['default'], type, options);
      if (!ok) return null;
    }
    return McpElicitationField(
      name: name,
      type: type,
      title: safeTitle,
      description: safeDescription,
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
        if (value is! String ||
            value.length > McpElicitation.maxValueLength ||
            McpElicitation.hasUnsafeDisplayText(value)) {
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

  static bool looksSecret(String name, String? format, {String? title}) {
    final normalizedFormat = format?.toLowerCase() ?? '';
    if (normalizedFormat.contains('password') ||
        normalizedFormat.contains('secret') ||
        normalizedFormat.contains('token')) {
      return true;
    }
    final normalizedText = '${name.toLowerCase()} ${title?.toLowerCase() ?? ''}';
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
      if (normalizedText.contains(marker)) return true;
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
        message.trim().isEmpty ||
        message.length > McpElicitation.maxMessageLength ||
        fieldsRaw is! List ||
        fieldsRaw.length > McpElicitation.maxFields) {
      return null;
    }
    final safeMessage = McpElicitation.sanitizeDisplayText(message).trim();
    if (safeMessage.isEmpty) return null;
    final fields = <McpElicitationField>[];
    for (final raw in fieldsRaw) {
      final field = McpElicitationField.fromNormalizedJson(raw);
      if (field == null) return null;
      if (fields.any((existing) => existing.name == field.name)) return null;
      fields.add(field);
    }
    return McpElicitationRequest(
      serverName: McpElicitation.sanitizeDisplayText(serverName),
      message: safeMessage,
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
    if (request.fields.isEmpty) {
      // A zero-field form is a plain confirmation: accept with empty content,
      // never with unrelated values.
      if (contentRaw != null && contentRaw is! Map) {
        return const McpElicitationDecision._(
          action: McpElicitation.actionDecline,
          failure: McpElicitationDecisionFailure(
            'INVALID_ELICITATION_CONTENT',
            'The submitted values cannot be encoded.',
          ),
        );
      }
      if (contentRaw is Map && contentRaw.isNotEmpty) {
        return const McpElicitationDecision._(
          action: McpElicitation.actionDecline,
          failure: McpElicitationDecisionFailure(
            'UNKNOWN_ELICITATION_FIELD',
            'The submitted values include a field that was not requested.',
          ),
        );
      }
      return const McpElicitationDecision._(
        action: McpElicitation.actionAccept,
        content: <String, dynamic>{},
      );
    }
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
        final allowed = failure == 'INVALID_ENUM_OPTION'
            ? ' Allowed values: '
                  '${field.options.map((option) => jsonEncode(option.value)).join(', ')}.'
            : '';
        return McpElicitationDecision._(
          action: McpElicitation.actionDecline,
          failure: McpElicitationDecisionFailure(
            failure,
            'The submitted value for "${field.name}" does not match the requested schema.$allowed',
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

  /// Validates one submitted value against a normalized form field.
  ///
  /// Returns a typed failure code, or `null` when the value is valid.
  static String? validateFieldValue(McpElicitationField field, Object? value) =>
      _validateValue(field, value);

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
            !McpElicitationFormats.matchesFormat(field.format!, value)) {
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
}
