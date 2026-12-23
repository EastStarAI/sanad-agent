/// One connector's tool selection: glob-aware include and exclude lists.
///
/// Precedence is fixed and documented once, here:
///
/// 1. the **user selection** persisted on the connector configuration,
/// 2. the **catalog default** declared by the connector catalog entry that
///    created the configuration,
/// 3. **every tool** the server offers when neither exists.
///
/// Inside one selection an exclude pattern always wins over an include
/// pattern, because exclusion is the safer direction: a user who removes a tool
/// must never receive it back through a broader include pattern.
///
/// An absent selection means "every tool". An *explicit empty* selection means
/// "no tool", and it is stored as `exclude: ['*']` rather than as two empty
/// lists: two empty lists are the absent value, so a stored empty choice could
/// silently widen into every tool on a later turn.
class McpToolSelection {
  const McpToolSelection({
    this.include = const <String>[],
    this.exclude = const <String>[],
  });

  /// A selection that enables every tool the server offers.
  static const McpToolSelection all = McpToolSelection();

  /// An explicit "no tool" selection the user made.
  ///
  /// Stored structurally as `exclude: ['*']` so it can never widen later.
  static const McpToolSelection none = McpToolSelection(exclude: ['*']);

  static const int maxPatterns = 64;
  static const int maxPatternLength = 128;

  /// Patterns that a tool name must match to be enabled. Empty matches all.
  final List<String> include;

  /// Patterns that disable a tool even when an include pattern matched it.
  final List<String> exclude;

  /// Whether this selection enables every tool.
  bool get isAll => include.isEmpty && exclude.isEmpty;

  /// Whether this selection enables no tool at all.
  bool get isNone => include.isEmpty && exclude.contains('*');

  /// Whether the server tool [toolName] is enabled by this selection.
  bool includes(String toolName) {
    final name = toolName.trim();
    if (name.isEmpty) return false;
    if (include.isNotEmpty && !_matchesAny(include, name)) return false;
    return !_matchesAny(exclude, name);
  }

  /// The subset of [toolNames] this selection enables, order preserved.
  List<String> apply(Iterable<String> toolNames) =>
      toolNames.where(includes).toList(growable: false);

  /// Encodes this selection for the connector configuration document.
  Map<String, dynamic> toJson() => {
    if (include.isNotEmpty) 'include': include,
    if (exclude.isNotEmpty) 'exclude': exclude,
  };

  McpToolSelection copyWith({List<String>? include, List<String>? exclude}) =>
      McpToolSelection(
        include: include ?? this.include,
        exclude: exclude ?? this.exclude,
      );

  /// Parses a stored or catalog-declared selection, rejecting unknown keys and
  /// non-string or oversized patterns.
  static McpToolSelection parse(Object? json) {
    if (json is! Map) {
      throw const FormatException('A tool selection must be an object.');
    }
    final include = _patterns(json, 'include');
    final exclude = _patterns(json, 'exclude');
    for (final key in json.keys) {
      if (key.toString() != 'include' && key.toString() != 'exclude') {
        throw FormatException('Unknown tool selection key: $key.');
      }
    }
    return McpToolSelection(
      include: List<String>.unmodifiable(include),
      exclude: List<String>.unmodifiable(exclude),
    );
  }

  /// Parses a stored selection for a runtime configuration.
  ///
  /// A document this build cannot read fails closed to "no tool": a malformed
  /// selection must never widen into every tool the server offers.
  static McpToolSelection parseStored(Object? json) {
    try {
      return parse(json);
    } on FormatException {
      return none;
    }
  }

  /// Whether [pattern] matches [toolName], case-insensitively.
  ///
  /// `*` matches any run of characters and `?` matches one character; every
  /// other character is literal, so a pattern is never a regular expression.
  static bool matches(String pattern, String toolName) {
    final trimmed = pattern.trim();
    if (trimmed.isEmpty) return false;
    final buffer = StringBuffer('^');
    for (final rune in trimmed.runes) {
      final character = String.fromCharCode(rune);
      switch (character) {
        case '*':
          buffer.write('.*');
        case '?':
          buffer.write('.');
        default:
          buffer.write(RegExp.escape(character));
      }
    }
    buffer.write(r'$');
    return RegExp(buffer.toString(), caseSensitive: false).hasMatch(toolName);
  }

  static bool _matchesAny(List<String> patterns, String toolName) =>
      patterns.any((pattern) => matches(pattern, toolName));

  static List<String> _patterns(Map<Object?, Object?> json, String key) {
    final raw = json[key];
    if (raw == null) return const <String>[];
    if (raw is! List) {
      throw FormatException('A tool selection "$key" must be a list.');
    }
    if (raw.length > maxPatterns) {
      throw FormatException('A tool selection "$key" is too long.');
    }
    final patterns = <String>[];
    for (final item in raw) {
      if (item is! String) {
        throw FormatException('A tool selection "$key" pattern must be text.');
      }
      final pattern = item.trim();
      if (pattern.isEmpty || pattern.length > maxPatternLength) {
        throw FormatException('A tool selection "$key" pattern is invalid.');
      }
      patterns.add(pattern);
    }
    return patterns;
  }

  @override
  bool operator ==(Object other) =>
      other is McpToolSelection &&
      _samePatterns(include, other.include) &&
      _samePatterns(exclude, other.exclude);

  @override
  int get hashCode => Object.hash(
    Object.hashAll(include),
    Object.hashAll(exclude),
  );

  @override
  String toString() => 'McpToolSelection(include: $include, exclude: $exclude)';

  static bool _samePatterns(List<String> left, List<String> right) {
    if (left.length != right.length) return false;
    for (var index = 0; index < left.length; index++) {
      if (left[index] != right[index]) return false;
    }
    return true;
  }
}

/// The tool selection a connector resolves to, applying the documented
/// precedence: user selection, then catalog default, then every tool.
///
/// The two stability rules that go with this precedence live where a selection
/// is written, not here:
///
/// - a probe that fails writes nothing, so the previous selection survives an
///   unreachable server or a refused authorization start, and
/// - an existing configuration never has its selection replaced by a catalog
///   default, because the stored value is the user's choice.
McpToolSelection resolveConnectorToolSelection({
  required McpToolSelection? userSelection,
  required McpToolSelection? catalogDefault,
}) => userSelection ?? catalogDefault ?? McpToolSelection.all;
