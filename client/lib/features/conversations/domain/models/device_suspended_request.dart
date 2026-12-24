class DeviceSuspendedRequest {
  final String requestId;
  final String sessionId;

  /// The tool call this request suspends, when the Agent named it. The payload
  /// already carries `tool_call_id`; keeping it lets the Background tasks tab
  /// join a waiting task to its pending card without a new request.
  final String? toolCallId;
  final String toolName;
  final String permissionClass;
  final String scope;
  final String? workspaceId;
  final String? workspaceName;
  final String? workspacePath;
  final Map<String, dynamic> toolInput;
  final Map<String, dynamic> tool;
  final DateTime? createdAt;

  const DeviceSuspendedRequest({
    required this.requestId,
    required this.sessionId,
    this.toolCallId,
    required this.toolName,
    required this.permissionClass,
    required this.scope,
    required this.workspaceId,
    required this.workspaceName,
    required this.workspacePath,
    required this.toolInput,
    required this.tool,
    this.createdAt,
  });

  factory DeviceSuspendedRequest.fromJson(Map<String, dynamic> json) {
    final toolInputMap = Map<String, dynamic>.from(
      json['tool_input'] as Map? ?? const {},
    );
    if (json.containsKey('questions')) {
      toolInputMap['questions'] = json['questions'];
    }
    if (json.containsKey('question')) {
      toolInputMap['question'] = json['question'];
    }
    // `system_request_secret` form description (Plan 84). It carries names
    // and labels only; values never travel to the Client in any payload.
    for (final key in const ['fields', 'reason', 'replaces', 'elicitation']) {
      if (json.containsKey(key)) toolInputMap[key] = json[key];
    }
    return DeviceSuspendedRequest(
      requestId: json['request_id']?.toString() ?? '',
      sessionId: json['session_id']?.toString() ?? '',
      toolCallId: json['tool_call_id']?.toString(),
      toolName: json['tool_name']?.toString() ?? '',
      permissionClass: json['permission_class']?.toString() ?? '',
      scope: json['scope']?.toString() ?? 'once',
      workspaceId: json['workspace_id']?.toString(),
      workspaceName: json['workspace_name']?.toString(),
      workspacePath: json['workspace_path']?.toString(),
      toolInput: toolInputMap,
      tool: Map<String, dynamic>.from(json['tool'] as Map? ?? const {}),
      createdAt: _parseCreatedAt(json['created_at'] ?? json['requested_at'] ?? json['timestamp']),
    );
  }

  static DateTime? _parseCreatedAt(Object? raw) {
    if (raw is! String || raw.isEmpty) return null;
    return DateTime.tryParse(raw)?.toUtc();
  }

  Map<String, dynamic> toJson() => {
    'request_id': requestId,
    'session_id': sessionId,
    if (toolCallId != null) 'tool_call_id': toolCallId,
    'tool_name': toolName,
    'permission_class': permissionClass,
    'scope': scope,
    'workspace_id': workspaceId,
    'workspace_name': workspaceName,
    'workspace_path': workspacePath,
    'tool_input': toolInput,
    'tool': tool,
    if (createdAt != null) 'created_at': createdAt!.toUtc().toIso8601String(),
  };

  String? get commandPreview => toolInput['command']?.toString();

  List<Map<String, dynamic>> get questions {
    final raw = toolInput['questions'] ?? tool['questions'] ?? toJson()['questions'];
    if (raw is List) {
      return List<Map<String, dynamic>>.from(
        raw.map((q) => Map<String, dynamic>.from(q as Map)),
      );
    }
    // Fallback to single question (backward compatibility)
    final singleQuestion = toolInput['question']?.toString() ?? toJson()['question']?.toString() ?? '';
    if (singleQuestion.isNotEmpty) {
      return [
        {
          'question': singleQuestion,
          'options': <String>[],
        },
      ];
    }
    return const [];
  }

  static const secretRequestToolName = 'system_request_secret';
  static const elicitationRequestToolName = 'mcp_elicitation';

  bool get isSecretRequest => toolName == secretRequestToolName;

  bool get isElicitationRequest =>
      toolName == elicitationRequestToolName ||
      toolInput['elicitation'] is Map ||
      tool['elicitation'] is Map;

  Map<String, dynamic> get _elicitationPayload {
    final raw = toolInput['elicitation'] ?? tool['elicitation'];
    return raw is Map ? Map<String, dynamic>.from(raw) : const {};
  }

  String get elicitationServerName =>
      _sanitizeDisplayText(_elicitationPayload['server_name']?.toString() ?? '');

  String get elicitationMessage {
    final raw = _elicitationPayload['message'];
    if (raw is! String || raw.length > 4000) return '';
    return _sanitizeDisplayText(raw);
  }

  /// Whether the daemon-provided form is complete and renderable. A zero-field
  /// form is valid (plain confirmation); a malformed field or message is not.
  bool get hasValidElicitationForm {
    final raw = _elicitationPayload['fields'];
    if (raw is! List || raw.length > 16) return false;
    if (elicitationMessage.trim().isEmpty) return false;
    for (final item in raw) {
      if (item is! Map || ElicitationRequestFieldSpec.tryParse(item) == null) {
        return false;
      }
    }
    return true;
  }

  List<ElicitationRequestFieldSpec> get elicitationFields {
    final raw = _elicitationPayload['fields'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map)
          if (ElicitationRequestFieldSpec.tryParse(item) case final field?)
            field,
    ];
  }

  /// Requested secret inputs, each with `name`, `label`, optional
  /// `description`, `masked` and `required`.
  List<SecretRequestFieldSpec> get secretFields {
    final raw = toolInput['fields'];
    if (raw is! List) return const [];
    return [
      for (final item in raw)
        if (item is Map && item['name'] is String && (item['name'] as String).isNotEmpty)
          SecretRequestFieldSpec(
            name: item['name'] as String,
            label: item['label']?.toString() ?? item['name'] as String,
            description: item['description']?.toString() ?? '',
            masked: item['masked'] is bool ? item['masked'] as bool : true,
            required: item['required'] is bool ? item['required'] as bool : true,
          ),
    ];
  }

  String get secretReason => toolInput['reason']?.toString() ?? '';

  /// Names whose stored value the submission replaces.
  Set<String> get secretReplaces {
    final raw = toolInput['replaces'];
    return raw is List ? {for (final name in raw) name.toString()} : const {};
  }

  String get scopeLabel {
    switch (scope) {
      case 'workspace':
        return 'workspace';
      case 'session':
        return 'session';
      default:
        return 'once';
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DeviceSuspendedRequest &&
        other.requestId == requestId &&
        other.sessionId == sessionId &&
        other.toolCallId == toolCallId &&
        other.toolName == toolName &&
        other.permissionClass == permissionClass &&
        other.scope == scope &&
        other.workspaceId == workspaceId &&
        other.workspaceName == workspaceName &&
        other.workspacePath == workspacePath &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(
    requestId,
    sessionId,
    toolCallId,
    toolName,
    permissionClass,
    scope,
    workspaceId,
    workspaceName,
    workspacePath,
    createdAt,
  );
}

/// One input of a secret request form.
class SecretRequestFieldSpec {
  final String name;
  final String label;
  final String description;
  final bool masked;
  final bool required;

  const SecretRequestFieldSpec({
    required this.name,
    required this.label,
    required this.description,
    required this.masked,
    required this.required,
  });
}
/// One input of a server-initiated MCP elicitation form.
class ElicitationRequestFieldSpec {
  final String name;
  final String type;
  final String title;
  final String description;
  final bool required;
  final bool masked;
  final String? format;
  final List<ElicitationRequestOptionSpec> options;
  final int? minLength;
  final int? maxLength;
  final num? minimum;
  final num? maximum;

  const ElicitationRequestFieldSpec({
    required this.name,
    required this.type,
    required this.title,
    required this.description,
    required this.required,
    required this.masked,
    required this.format,
    required this.options,
    required this.minLength,
    required this.maxLength,
    required this.minimum,
    required this.maximum,
  });

  static ElicitationRequestFieldSpec? tryParse(Map raw) {
    final name = raw['name'];
    final type = raw['type'];
    if (name is! String ||
        name.isEmpty ||
        name.length > 128 ||
        _hasUnsafeDisplayText(name)) {
      return null;
    }
    if (type is! String ||
        !const {'string', 'number', 'integer', 'boolean'}.contains(type)) {
      return null;
    }
    final rawTitle = raw['title'];
    if (rawTitle != null &&
        (rawTitle is! String || rawTitle.length > 200)) {
      return null;
    }
    final rawDescription = raw['description'];
    if (rawDescription != null &&
        (rawDescription is! String || rawDescription.length > 1000)) {
      return null;
    }
    final title = _sanitizeDisplayText((rawTitle as String?) ?? '');
    final description = _sanitizeDisplayText((rawDescription as String?) ?? '');
    final rawFormat = raw['format'];
    if (rawFormat != null &&
        (rawFormat is! String || rawFormat.isEmpty || rawFormat.length > 64)) {
      return null;
    }
    final format = rawFormat as String?;
    final optionsRaw = raw['options'];
    if (optionsRaw != null && (optionsRaw is! List || optionsRaw.length > 64)) {
      return null;
    }
    final options = <ElicitationRequestOptionSpec>[];
    if (optionsRaw is List && optionsRaw.isNotEmpty) {
      if (type != 'string') return null;
      for (final item in optionsRaw) {
        if (item is! Map || item['value'] is! String) return null;
        final value = item['value'] as String;
        if (value.length > 160 || _hasUnsafeDisplayText(value)) return null;
        final rawLabel = item['label'];
        if (rawLabel != null &&
            (rawLabel is! String || rawLabel.length > 200)) {
          return null;
        }
        final label = _sanitizeDisplayText((rawLabel as String?) ?? value);
        if (options.any((existing) => existing.value == value)) return null;
        options.add(
          ElicitationRequestOptionSpec(
            value: value,
            label: label.trim().isEmpty ? value : label,
          ),
        );
      }
    }
    final maskedRaw = raw['masked'];
    if (maskedRaw != null && maskedRaw is! bool) return null;
    // Never unmask a secret-looking field just because a payload says so.
    final masked =
        maskedRaw == true || _looksSecret(name, format, title: title);
    final minLength = raw['min_length'];
    final maxLength = raw['max_length'];
    final minimum = raw['minimum'];
    final maximum = raw['maximum'];
    return ElicitationRequestFieldSpec(
      name: name,
      type: type,
      title: title,
      description: description,
      required: raw['required'] == true,
      masked: masked,
      format: format,
      options: List.unmodifiable(options),
      minLength: minLength is int ? minLength : null,
      maxLength: maxLength is int ? maxLength : null,
      minimum: minimum is num ? minimum : null,
      maximum: maximum is num ? maximum : null,
    );
  }

  static bool _looksSecret(String name, String? format, {String? title}) {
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

  String get label => title.isEmpty ? displayName : title;

  String get displayName => _sanitizeDisplayText(name);

  bool get isBoolean => type == 'boolean';
  bool get isInteger => type == 'integer';
  bool get isNumber => type == 'number';
  bool get isString => type == 'string';
  bool get isEnum => options.isNotEmpty;
}

class ElicitationRequestOptionSpec {
  final String value;
  final String label;

  const ElicitationRequestOptionSpec({required this.value, required this.label});
}

bool _hasUnsafeDisplayText(String value) {
  for (final rune in value.runes) {
    if (_isUnsafeDisplayRune(rune)) return true;
  }
  return false;
}

String _sanitizeDisplayText(String value) {
  var normalized = value;
  if (normalized.contains('\r')) {
    normalized = normalized.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
  }
  final needsFold = _containsFullwidthAscii(normalized);
  if (!needsFold && !_hasUnsafeDisplayText(normalized)) return normalized;
  final buffer = StringBuffer();
  for (final rune in normalized.runes) {
    if (_isUnsafeDisplayRune(rune)) continue;
    buffer.writeCharCode(_foldFullwidthAscii(rune));
  }
  return buffer.toString();
}

bool _containsFullwidthAscii(String value) {
  for (final rune in value.runes) {
    if ((rune >= 0xFF01 && rune <= 0xFF5E) || rune == 0x3000) return true;
  }
  return false;
}

int _foldFullwidthAscii(int rune) {
  if (rune >= 0xFF01 && rune <= 0xFF5E) return rune - 0xFEE0;
  if (rune == 0x3000) return 0x20;
  return rune;
}

bool _isUnsafeDisplayRune(int rune) {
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
