/// Central secrets redactor for runtime notice messages and logs (Plan 30
/// §3.25, §6; hermes research §4.3).
///
/// Provider error bodies and exception strings can leak API keys, bearer
/// tokens, `x-api-key` headers, and authorization fragments into the single
/// `message` field the agent builds for clients and into daemon logs. This
/// redactor is the single owner of secret scrubbing so neither
/// [RuntimeRecoveryService] nor [AgentRunner] re-implement ad-hoc masking.
///
/// It is intentionally conservative: when in doubt it redacts a span rather
/// than leaks it. It never re-interprets the *meaning* of a provider message
/// — it only strips secret-shaped substrings.
///
/// Coverage is by shape, not by vendor list: a self-identifying key (a known
/// prefix), a name/value pair (`token=…`, `token: …`), a named CLI flag
/// (`--token abc123`), or a named JSON field. A credential with no name, no
/// recognizable prefix, and no assignment — a bare positional argument such as
/// `-p hunt4`, or a value that continues on the next line — cannot be told
/// apart from ordinary text, so it is not detected and must not be composed
/// into a low-trust surface in the first place.
class SecretsRedactor {
  const SecretsRedactor();

  /// Verified user-secret values the shared redactor also masks by exact
  /// match, so a value with no key shape is still scrubbed after it is stored.
  static final Map<String, String> _storedValues = {};

  /// Registers a verified stored value under its secret [name].
  static void registerStoredValue({
    required String name,
    required String value,
  }) {
    if (value.isEmpty) return;
    _storedValues[value] = name;
  }

  // Pre-compiled patterns. Built once.
  static final RegExp _urlCredentials = RegExp(r'(://)[^/\s:@]+:[^/\s@]+@');
  static final RegExp _accountId = RegExp(r'\b(acct|org)_[A-Za-z0-9]{6,}\b');
  static final RegExp _keyPrefix = RegExp(
    r'\b(sk|nvapi|pk|rk|cr)-[A-Za-z0-9_\-]{12,}\b',
  );

  /// AWS access key ids are self-identifying: a documented four-letter key-id
  /// prefix followed by upper-case alphanumerics (`AKIA…`, `ASIA…`, and the
  /// same shape for IAM roles, groups, and STS sessions).
  static final RegExp _awsKeyId = RegExp(
    r'\b(AKIA|ASIA|AGPA|AIDA|AROA|ANPA|ANVA|ASCA)[A-Z0-9]{16,}',
  );

  /// Source-host tokens keep a readable prefix and a long opaque body:
  /// GitHub's `ghp_`/`gho_`/`ghu_`/`ghs_`/`ghr_` families, its fine-grained
  /// `github_pat_` form, and GitLab's `glpat-`.
  static final RegExp _sourceHostToken = RegExp(
    r'\b(gh[pousr]_|github_pat_|glpat-)[A-Za-z0-9_\-]{16,}',
  );

  /// The shorter GitHub form main recognized, boundary included: a token in
  /// prose keeps its trailing word boundary, so a dotted suffix stays visible
  /// to the header rule instead of being half-masked.
  static final RegExp _githubToken = RegExp(
    r'\b(gh[pousr]|github_pat)_[A-Za-z0-9_]{12,}\b',
  );
  static final RegExp _authHeader = RegExp(
    r'(authorization|x-api-key|x-amz-security-token)\s*[:=]\s*[A-Za-z0-9_\-\.=:]+',
    caseSensitive: false,
  );
  static final RegExp _bearer = RegExp(
    r'\bbearer\s+[A-Za-z0-9_\-\.=:]+',
    caseSensitive: false,
  );

  /// A credential named and assigned in one expression: `api_key=VALUE`,
  /// `token: VALUE`, and the flag form `--password=VALUE` (the `\b` holds
  /// between the dash and the name).
  ///
  /// The value floor is four characters, not eight: a short flag password such
  /// as `--password=hunt4` is still a credential.
  static final RegExp _assignment = RegExp(
    r'\b(api[_-]?key|apikey|secret|client[_-]?secret|token|password|passwd|access[_-]?token|refresh[_-]?token|auth[_-]?token|private[_-]?key)\b\s*[:=]\s*[A-Za-z0-9_\-\.=:/+]{4,}',
    caseSensitive: false,
  );

  /// A named CLI flag whose value is the next word: `--token abc123`,
  /// `-password hunt4`. The flag name is diagnostic, the value is not. A value
  /// that opens with a quote is a quoted value and is masked whole
  /// (`--token="sample"`); otherwise a quote ends it, because there it can
  /// only be the closing quote of an enclosing JSON string.
  ///
  /// The quoted arm refuses a false opener: a quote whose content is followed
  /// by `,"next":` opens the next JSON member, not a quoted operand
  /// (`--token=","ok":true`). This is a boundary check, not a JSON lexer.
  static final RegExp _flagSecret = RegExp(
    r'(?<![\w-])(--?(?:api[_-]?key|apikey|secret|client[_-]?secret|token|password|passwd|access[_-]?token|refresh[_-]?token|auth[_-]?token|private[_-]?key))(?:\s*=\s*|\s+)(?:"(?!\s*,\s*"(?:[^"\\]|\\.)*"\s*:)[^"]*"|[^\s"]+)',
    caseSensitive: false,
  );

  /// A JSON credential field. A quoted value is one JSON string, escapes
  /// included, so its closing quote is part of the match and a comma or
  /// escaped quote inside it never splits the field; a bare value keeps the
  /// legacy bounded class.
  static final RegExp _jsonField = RegExp(
    r'"(api[_-]?key|apikey|secret|token|password|access[_-]?token|refresh[_-]?token|authorization)"\s*:\s*(?:"(?:[^"\\]|\\.)*"|[^",}]{4,})',
    caseSensitive: false,
  );
  static final RegExp _sensitiveFieldName = RegExp(
    r'^(authorization|proxy-authorization|x-api-key|x-goog-api-key|x-amz-security-token|api[_-]?key|apikey|secret|secrets|token|password|access[_-]?token|refresh[_-]?token)$',
    caseSensitive: false,
  );

  /// Redacts secret-shaped substrings from [input] and returns the scrubbed
  /// text. Returns an empty string unchanged.
  ///
  /// Recognized patterns:
  /// - `sk-…`, `nvapi-…`, and similar `prefix-…` long-lived API keys.
  /// - AWS access key ids (`AKIA…`, `ASIA…`) and source-host tokens (`ghp_…`,
  ///   `github_pat_…`, `glpat-…`).
  /// - `Bearer <token>` authorization headers.
  /// - `x-api-key: <value>` and `api_key`/`apikey` assignments, including the
  ///   flag form `--password=hunt4`.
  /// - A named CLI flag with its value in the next word: `--token abc123`.
  /// - `Authorization: <scheme> <token>` headers.
  /// - JSON credential fields (`"api_key":"…"`).
  /// - Exact verified user-secret values registered by `UserSecretVault.store`.
  String redact(String input) {
    if (input.isEmpty) return input;
    final streams = [
      for (final rule in _rules) _RuleStream(rule.$1, input, rule.$2),
    ];
    for (final stream in streams) {
      stream.advance();
    }
    final buffer = StringBuffer();
    var cursor = 0;
    var hit = false;
    while (true) {
      _RuleStream? first;
      for (final stream in streams) {
        final pending = stream.pending;
        if (pending == null) continue;
        if (first == null || _precedes(pending, first.pending!)) first = stream;
      }
      if (first == null) break;
      hit = true;
      final lead = first.pending!;
      var end = lead.end;
      // Union every pending span that intersects the union, transitively: a
      // nested rule can extend its end, and a longer run of them can extend it
      // again. Each stream advances once per consumed span, so no suffix is
      // retried.
      while (true) {
        _RuleStream? next;
        for (final stream in streams) {
          final pending = stream.pending;
          if (pending == null || pending.start >= end) continue;
          if (next == null || pending.start < next.pending!.start) {
            next = stream;
          }
        }
        if (next == null) break;
        final pending = next.pending!;
        if (pending.end > end) end = pending.end;
        next.advance();
      }
      buffer
        ..write(input.substring(cursor, lead.start))
        ..write(lead.label)
        ..write(lead.mask);
      cursor = end;
    }
    final regexRedacted = hit
        ? (buffer..write(input.substring(cursor))).toString()
        : input;
    return _redactStoredValues(regexRedacted);
  }

  static String _redactStoredValues(String text) {
    if (_storedValues.isEmpty) return text;
    final entries = _storedValues.entries.toList()
      ..sort((a, b) => b.key.length.compareTo(a.key.length));
    var out = text;
    for (final entry in entries) {
      out = out.replaceAll(entry.key, '[REDACTED:${entry.value}]');
    }
    return out;
  }

  /// Whether [a] is rendered before [b]: leftmost start, then the longer span,
  /// then the structured form.
  static bool _precedes(_RedactionHit a, _RedactionHit b) =>
      a.start < b.start ||
      (a.start == b.start &&
          (a.end > b.end || (a.end == b.end && a.structured && !b.structured)));

  /// Every rule with the legacy spelling it renders for an isolated match.
  static final List<(RegExp, _RedactionHit Function(RegExpMatch))> _rules = [
    (_bearer, (m) => _RedactionHit.of(m, 'Bearer', ' ***')),
    (_urlCredentials, (m) => _RedactionHit.of(m, m[1]!, '***:***@')),
    (_authHeader, (m) => _RedactionHit.of(m, m[1]!, ': ***')),
    (_assignment, (m) => _RedactionHit.of(m, m[1]!, ': ***')),
    (_flagSecret, (m) => _RedactionHit.of(m, m[1]!, ' ***')),
    (
      _jsonField,
      (m) => _RedactionHit.of(m, '"${m[1]}"', ': "***"', structured: true),
    ),
    (_accountId, (m) => _RedactionHit.of(m, m[1]!, '-***')),
    (_keyPrefix, (m) => _RedactionHit.of(m, m[1]!, '-***')),
    (_awsKeyId, (m) => _RedactionHit.of(m, m[1]!, '***')),
    (_githubToken, (m) => _RedactionHit.of(m, '${m[1]}_', '***')),
    (_sourceHostToken, (m) => _RedactionHit.of(m, m[1]!, '***')),
  ];

  /// Whether [key] names a credential-bearing field or header (for example
  /// `Authorization`, `x-api-key`, `api-key`, `api_key`, `token`).
  bool isSensitiveFieldName(String key) => _sensitiveFieldName.hasMatch(key);

  /// Recursively redacts secret-shaped substrings from JSON-compatible values.
  ///
  /// This keeps the original structure intact so persisted runtime payloads and
  /// continuation metadata remain debuggable without leaking secrets.
  dynamic redactValue(dynamic value) {
    if (value == null) return null;
    if (value is String) return redact(value);
    if (value is Map) {
      return Map<String, dynamic>.fromEntries(
        value.entries.map((entry) {
          final key = entry.key.toString();
          final nextValue = _sensitiveFieldName.hasMatch(key)
              ? '***'
              : redactValue(entry.value);
          return MapEntry(key, nextValue);
        }),
      );
    }
    if (value is Iterable) {
      return value.map(redactValue).toList(growable: false);
    }
    return value;
  }

  Map<String, dynamic> redactMap(Map input) =>
      Map<String, dynamic>.from(redactValue(input) as Map);

  /// Formats [value] for log interpolation without echoing secret fields.
  String redactForLog(Object? value) {
    final redacted = redactValue(value);
    return redacted == null ? 'null' : redacted.toString();
  }
}

/// One redaction span: [start]..[end] of the original text, rendered as
/// [label] followed by [mask].
class _RedactionHit {
  const _RedactionHit({
    required this.start,
    required this.end,
    required this.label,
    required this.mask,
    this.structured = false,
  });

  factory _RedactionHit.of(
    RegExpMatch match,
    String label,
    String mask, {
    bool structured = false,
  }) => _RedactionHit(
    start: match.start,
    end: match.end,
    label: label,
    mask: mask,
    structured: structured,
  );

  final int start;
  final int end;
  final String label;
  final String mask;

  /// Whether the span owns a JSON field, which wins an equal-span tie.
  final bool structured;

  /// The same span widened to [end].
  _RedactionHit withEnd(int end) => end == this.end
      ? this
      : _RedactionHit(
          start: start,
          end: end,
          label: label,
          mask: mask,
          structured: structured,
        );
}

/// One rule's forward stream with at most one pending span.
///
/// A rule can match inside its own hit (`x-api-key: x-api-key: value`), and
/// `allMatches` alone would skip those starts. After a hit the stream restarts
/// one character in and widens the run end while a nested hit extends it; the
/// first nested hit that does not extend it ends the run, and the stream
/// resumes at the run end, so no suffix is scanned twice for nothing.
class _RuleStream {
  _RuleStream(this._pattern, this._input, this._build)
    : _matches = _pattern.allMatches(_input).iterator;

  final RegExp _pattern;
  final String _input;
  final _RedactionHit Function(RegExpMatch) _build;
  Iterator<RegExpMatch> _matches;
  _RedactionHit? pending;

  void advance() {
    while (_matches.moveNext()) {
      final match = _matches.current;
      if (match.start == match.end) continue;
      var end = match.end;
      var from = match.start + 1;
      while (true) {
        final nested = _pattern.allMatches(_input, from).iterator;
        if (!nested.moveNext()) break;
        final inner = nested.current;
        // shortcut: a nested hit that starts at or after the run end, or ends
        // inside it, cannot extend the union, so the run ends here. The fully
        // spaced repeated header is handled; the compact
        // `x-api-key: x-api-key:x-api-key:` spelling is constructed diagnostic
        // text, not a header serialization, and is accepted as a limit.
        if (inner.start >= end || inner.end <= end) break;
        end = inner.end;
        from = inner.start + 1;
      }
      _matches = _pattern.allMatches(_input, end).iterator;
      pending = _build(match).withEnd(end);
      return;
    }
    pending = null;
  }
}
