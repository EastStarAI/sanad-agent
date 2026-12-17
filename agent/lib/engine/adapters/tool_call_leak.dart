/// Shared owner for leaked textual tool-call markup across provider routes.
///
/// The pattern set stays conservative: a Codex/Harmony `to=functions.<name>`
/// serialization, a Codex-CLI-style shell JSON object only after an action
/// lead-in line, and the recorded DeepSeek DSML invoke/calls shape. Markup
/// inside fenced or inline code and inside clearly quoted spans is a normal
/// answer, not a leak.
library;

/// Terminal classification metadata shared by adapters and the runner.
class ToolCallLeak {
  static const String causeMetadataKey = 'incomplete_cause';
  static const String causeMetadataValue = 'tool_call_leak';

  /// Plain, markup-free cause shown when the single re-request also leaks.
  static const String failureMessage =
      'The provider returned tool markup instead of a structured call. '
      'Retry the turn.';

  /// Outbound-only instruction for the single leak re-request.
  static const String retryInstruction =
      'The previous response wrote tool-call markup as plain text instead of '
      'a structured tool call. If a tool call is needed, emit it through the '
      'structured tool-call channel.';

  static const String codexOpener = 'to=functions.';
  static const String dsmlOpener = '<｜DSML｜';

  static final RegExp codexLeakPattern = RegExp(
    '(?:^|[\\s>|])$codexOpener[A-Za-z_][\\w.]*',
    caseSensitive: false,
  );

  static const String _shellJsonLead = r'(?:^|\n)\s*\{';
  static const String _shellJsonTail =
      r'\s*"cmd"\s*:\s*"(?:\\.|[^"\\])*"'
      r'(?:\s*,\s*"[A-Za-z_][\\w-]*"\s*:\s*(?:"(?:\\.|[^"\\])*"|true|false|null|-?\d+(?:\.\d+)?))*\s*\}\s*$';
  static final RegExp _shellJsonLeakPattern = RegExp(
    '$_shellJsonLead$_shellJsonTail',
  );
  static final RegExp _shellJsonLeadPattern = RegExp(_shellJsonLead);

  static final RegExp _actionLeadInPattern = RegExp(
    r"^(?:(?:next|first|then|okay|ok|alright)\b[\s,—–-]*)?(?:sure,\s*)?"
    r"(?:now\s+)?(?:let\s+me\s+|i(?:'|’)?ll\s+|i\s+will\s+|i(?:'|’)?m\s+|"
    r"i\s+am\s+)?(?:creat(?:e|ing)|writ(?:e|ing)|runn?(?:ing)?|"
    r"execut(?:e|ing)|check(?:ing)?|verif(?:y|ying)|updat(?:e|ing)|"
    r"install(?:ing)?|edit(?:ing)?|mak(?:e|ing))\b",
    caseSensitive: false,
  );

  static final RegExp _dsmlLeakPattern = RegExp(
    '<｜DSML｜\\s*(?:function_)?(?:invoke|calls|call)\\b[\\s\\S]*?'
    '(?:name\\s*=|</｜DSML｜\\s*(?:invoke|calls|call|parameter)>)',
    caseSensitive: false,
  );

  /// Earliest index where a streamed candidate may begin, derived from the
  /// same pattern grammar the terminal classifier accepts.
  static int? candidateStart(String text) {
    final lower = text.toLowerCase();
    int? earliest;
    void consider(int? index) {
      if (index == null || index < 0) return;
      if (earliest == null || index < earliest!) earliest = index;
    }

    consider(lower.indexOf(codexOpener.toLowerCase()));
    consider(lower.indexOf(dsmlOpener.toLowerCase()));
    final shell = _shellJsonLeadPattern.firstMatch(text);
    if (shell != null) consider(shell.end - 1);
    return earliest;
  }

  /// Longest trailing suffix of [text] that can still become a candidate.
  static int candidatePrefixSuffix(String text) {
    final lower = text.toLowerCase();
    final max = lower.length < 24 ? lower.length : 24;
    for (var length = max; length > 0; length--) {
      final suffix = lower.substring(lower.length - length);
      if (codexOpener.toLowerCase().startsWith(suffix) ||
          dsmlOpener.toLowerCase().startsWith(suffix)) {
        return length;
      }
    }
    return 0;
  }

  /// True when [text] is a leaked tool-call serialization rather than prose.
  static bool isLeak(String text) {
    if (text.isEmpty) return false;
    final spans = _protectedSpans(text);
    for (final match in codexLeakPattern.allMatches(text)) {
      if (!_overlapsProtected(match.start, match.end, spans)) return true;
    }
    for (final match in _dsmlLeakPattern.allMatches(text)) {
      if (!_overlapsProtected(match.start, match.end, spans)) return true;
    }
    for (final match in _shellJsonLeakPattern.allMatches(text)) {
      if (_overlapsProtected(match.start, match.end, spans)) continue;
      final leadIn = text.substring(0, match.start).trim().split('\n');
      if (leadIn.isNotEmpty &&
          _actionLeadInPattern.hasMatch(leadIn.last.trim())) {
        return true;
      }
    }
    return false;
  }
}

/// Raised when a turn's leak re-request budget is exhausted.
class ToolCallLeakException implements Exception {
  const ToolCallLeakException();

  @override
  String toString() => ToolCallLeak.failureMessage;
}

/// A protected text range (fenced/inline code or quoted span).
class _Span {
  final int start;
  final int end;
  const _Span(this.start, this.end);
}

List<_Span> _protectedSpans(String text) {
  final fences = <_Span>[];

  // Fenced code blocks are line-delimited and may stay unclosed.
  var inFence = false;
  var fenceStart = 0;
  var offset = 0;
  for (final line in text.split('\n')) {
    final lineStart = offset;
    final lineEnd = lineStart + line.length;
    offset = lineEnd + 1;
    final trimmed = line.trimLeft();
    final isFence = trimmed.startsWith('```') || trimmed.startsWith('~~~');
    if (!isFence) continue;
    if (inFence) {
      fences.add(_Span(fenceStart, lineEnd));
      inFence = false;
    } else {
      fenceStart = lineStart;
      inFence = true;
    }
  }
  if (inFence) fences.add(_Span(fenceStart, text.length));

  final spans = <_Span>[...fences];

  // Markdown blockquote lines quote their content explicitly.
  offset = 0;
  for (final line in text.split('\n')) {
    final lineStart = offset;
    final lineEnd = lineStart + line.length;
    offset = lineEnd + 1;
    if (line.trimLeft().startsWith('>')) {
      spans.add(_Span(lineStart, lineEnd));
    }
  }

  // Inline code and quoted spans inside non-fenced text.
  var index = 0;
  while (index < text.length) {
    final fence = _fenceAt(fences, index);
    if (fence != null) {
      index = fence.end;
      continue;
    }
    final char = text[index];
    if (char == '`') {
      final close = _findClosing(text, index, '`');
      if (close != -1) {
        spans.add(_Span(index, close + 1));
        index = close + 1;
        continue;
      }
    }
    final closingQuote = _closingQuoteFor(char);
    if (closingQuote != null) {
      if (char == "'" &&
          index > 0 &&
          _isWordChar(text.codeUnitAt(index - 1))) {
        index++;
        continue;
      }
      final close = _findClosing(text, index, closingQuote);
      if (close != -1) {
        spans.add(_Span(index, close + 1));
        index = close + 1;
        continue;
      }
    }
    index++;
  }
  return spans;
}

_Span? _fenceAt(List<_Span> fences, int index) {
  for (final fence in fences) {
    if (index >= fence.start && index < fence.end) return fence;
  }
  return null;
}

String? _closingQuoteFor(String opening) => switch (opening) {
      '"' => '"',
      "'" => "'",
      '“' => '”',
      '‘' => '’',
      '«' => '»',
      _ => null,
    };

int _findClosing(String text, int openIndex, String delimiter) {
  final newline = text.indexOf('\n', openIndex + 1);
  final limit = newline == -1 ? text.length : newline;
  var index = openIndex + 1;
  while (index < limit) {
    final char = text[index];
    if (char == '\\') {
      index += 2;
      continue;
    }
    if (char == delimiter) return index;
    index++;
  }
  return -1;
}

bool _isWordChar(int codeUnit) =>
    (codeUnit >= 48 && codeUnit <= 57) ||
    (codeUnit >= 65 && codeUnit <= 90) ||
    (codeUnit >= 97 && codeUnit <= 122) ||
    codeUnit == 95;

bool _overlapsProtected(int start, int end, List<_Span> spans) {
  for (final span in spans) {
    if (start >= span.start && end <= span.end) return true;
  }
  return false;
}

/// Stages ambiguous streamed content before it can reach the user.
///
/// Text before the first candidate marker streams immediately. From a
/// candidate opener onward, text is held until [finish] receives the terminal
/// wire call list and decides whether the held tail is a leak. A candidate
/// inside fenced code is still held and then released unchanged by the shared
/// classifier.
class ToolCallLeakStage {
  final _held = StringBuffer();
  String _pending = '';
  bool _holding = false;
  bool _leaked = false;

  bool get leaked => _leaked;

  /// Feeds visible content; returns the portion safe to emit immediately.
  String feed(String chunk) {
    if (chunk.isEmpty || _leaked) return '';
    if (_holding) {
      _held.write(chunk);
      return '';
    }
    final combined = _pending + chunk;
    _pending = '';
    final start = ToolCallLeak.candidateStart(combined);
    if (start != null) {
      _holding = true;
      _held.write(combined.substring(start));
      return combined.substring(0, start);
    }
    final hold = ToolCallLeak.candidatePrefixSuffix(combined);
    if (hold == 0) return combined;
    _pending = combined.substring(combined.length - hold);
    return combined.substring(0, combined.length - hold);
  }

  /// Finalizes classification. When [hasWireToolCalls] is true the held tail
  /// is released untouched; otherwise the shared classifier decides.
  String finish({
    required String fullText,
    required bool hasWireToolCalls,
  }) {
    final carried = '$_pending${_held.toString()}';
    _pending = '';
    _held.clear();
    _holding = false;
    if (_leaked) return '';
    if (hasWireToolCalls) return carried;
    if (ToolCallLeak.isLeak(fullText)) {
      _leaked = true;
      return '';
    }
    return carried;
  }

}
