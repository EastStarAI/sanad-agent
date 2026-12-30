import 'dart:convert';

/// Stored titles never exceed this, untouched by the new input shape.
const int _maxStoredTitleLength = 80;

/// Output longer than this is an answer to the opener, not a name for it.
const int _maxTitleWords = 12;

/// The examples in the prompt. A reply that repeats one of them is a model
/// echo, never a title for this conversation.
const List<String> _promptExamples = [
  'Fix flaky daemon restart test',
  'Help with code',
  'How to debug the failing macOS dictation test',
];

enum TitleRejection { none, empty, fragment, answerShaped, exampleEcho }

class TitleExtraction {
  const TitleExtraction.title(this.title) : rejection = TitleRejection.none;

  const TitleExtraction.reject(this.rejection) : title = null;

  final String? title;
  final TitleRejection rejection;
}

class _StructuredTitle {
  const _StructuredTitle.structured(this.title) : isStructured = true;

  const _StructuredTitle.notStructured() : title = null, isStructured = false;

  final String? title;
  final bool isStructured;
}

/// Truncates without splitting a surrogate pair, so an emoji or a non-BMP
/// character at the boundary is dropped whole instead of becoming garbage.
String truncateTitleText(String value, int limit) {
  if (value.length <= limit) return value;
  var end = limit;
  if (end > 0 && _isHighSurrogate(value.codeUnitAt(end - 1))) {
    end -= 1;
  }
  return value.substring(0, end);
}

bool _isHighSurrogate(int unit) => unit >= 0xD800 && unit <= 0xDBFF;

/// Extracts one title from a provider reply.
///
/// Tolerant by design: every opening brace is tried in turn, a prose preamble
/// ending in a title label is stripped to the labelled text, and an empty
/// remainder is rejected. A reply that opens a structured `"title"` object
/// without closing it is rejected outright — a truncated fragment must never
/// become a name — and a reply that reads like an answer, or that repeats one
/// of the prompt's own examples (unless the user's own [opener] says exactly
/// that text), is rejected too.
TitleExtraction extractTitleFromReply(String rawContent, {String opener = ''}) {
  final stripped = _stripReasoningAndMarkup(rawContent);
  if (stripped.isEmpty) {
    return const TitleExtraction.reject(TitleRejection.empty);
  }

  final structured = _structuredTitle(stripped);
  if (structured.isStructured) {
    if (structured.title == null) {
      return const TitleExtraction.reject(TitleRejection.fragment);
    }
    return _validate(structured.title!, opener: opener);
  }

  final line = _firstProseLine(stripped);
  if (line.isEmpty) {
    return const TitleExtraction.reject(TitleRejection.empty);
  }
  if (_looksTruncatedStructured(line)) {
    return const TitleExtraction.reject(TitleRejection.fragment);
  }
  return _validate(line, opener: opener);
}

TitleExtraction _validate(String candidate, {String opener = ''}) {
  final cleaned = _cleanTitle(candidate);
  if (cleaned.isEmpty) {
    return const TitleExtraction.reject(TitleRejection.empty);
  }
  if (_wordCount(cleaned) > _maxTitleWords) {
    return const TitleExtraction.reject(TitleRejection.answerShaped);
  }
  final normalized = _normalizeForComparison(cleaned);
  final normalizedOpener = _normalizeForComparison(opener);
  for (final example in _promptExamples) {
    final normalizedExample = _normalizeForComparison(example);
    // A reply that repeats an example is a model echo — unless the user's own
    // opener is that text, where the same words are a legitimate title.
    if (normalized == normalizedExample &&
        normalizedOpener != normalizedExample) {
      return const TitleExtraction.reject(TitleRejection.exampleEcho);
    }
  }
  return TitleExtraction.title(cleaned);
}

String _normalizeForComparison(String value) => value
    .toLowerCase()
    .replaceAll(RegExp(r'[^\w\u0600-\u06FF]+'), ' ')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

int _wordCount(String value) => RegExp(r'\S+').allMatches(value).length;

/// Reads a JSON object that carries `title`.
///
/// [_StructuredTitle.isStructured] is true when the reply looks like a
/// JSON-style reply at all; [title] is then the extracted title, or null when
/// the object could not be parsed (a fragment) or carried no title.
_StructuredTitle _structuredTitle(String content) {
  final unfenced = content
      .replaceAll(RegExp(r'```[a-zA-Z]*'), '')
      .replaceAll('```', '')
      .trim();
  if (!unfenced.contains('{')) {
    return unfenced.contains('"title"')
        ? const _StructuredTitle.structured(null)
        : const _StructuredTitle.notStructured();
  }
  // A preamble may carry its own brace (a code sample, a `{` in prose), so
  // every opening brace is tried in turn until one parses into a title.
  // A brace that is never closed marks the rest as broken and ends the scan.
  var unterminated = false;
  var sawTitleKey = false;
  for (
    var start = unfenced.indexOf('{');
    start >= 0;
    start = unfenced.indexOf('{', start + 1)
  ) {
    final object = _balancedJsonObject(unfenced, start);
    if (object == null) {
      if (unfenced.substring(start).contains('"title"')) unterminated = true;
      break;
    }
    final decoded = _tryDecode(object);
    if (decoded == null) {
      sawTitleKey = sawTitleKey || object.contains('"title"');
      continue;
    }
    final title = decoded['title'];
    if (title is String && title.trim().isNotEmpty) {
      return _StructuredTitle.structured(title);
    }
    sawTitleKey = true;
  }
  if (unterminated) return const _StructuredTitle.structured(null);
  return sawTitleKey
      ? const _StructuredTitle.structured(null)
      : const _StructuredTitle.notStructured();
}

/// The first balanced `{...}` object starting at [start], respecting quoted
/// strings so a brace inside a title cannot unbalance it.
String? _balancedJsonObject(String value, int start) {
  var depth = 0;
  var inString = false;
  var escaped = false;
  for (var index = start; index < value.length; index++) {
    final char = value[index];
    if (inString) {
      if (escaped) {
        escaped = false;
      } else if (char == r'\') {
        escaped = true;
      } else if (char == '"') {
        inString = false;
      }
      continue;
    }
    if (char == '"') {
      inString = true;
    } else if (char == '{') {
      depth++;
    } else if (char == '}') {
      depth--;
      if (depth == 0) return value.substring(start, index + 1);
    }
  }
  return null;
}

Map<String, dynamic>? _tryDecode(String value) {
  try {
    final decoded = jsonDecode(value);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return null;
}

/// The first line of prose in [value], with common labels removed.
String _firstProseLine(String value) {
  for (final line in value.split('\n')) {
    var candidate = line.trim();
    if (candidate.isEmpty) continue;
    candidate = candidate.replaceAll(RegExp(r'^[-*•]\s*'), '').trim();
    // A reply that opens with a lead-in sentence ending in a title label
    // ("Here is a title for this conversation: ...") still names the title
    // after the label. The lead-in must begin the line, so a real title that
    // merely mentions a title label ("Fix the title: update README") stays
    // whole. A label with nothing after it is a reply with no title at all.
    final preamble = RegExp(
      r"^(?:here(?:'s|’s| is)|this is|that is|it is|below is|"
      r"the following is|the title (?:is|would be|could be|should be))"
      r'\b[^:\n]{0,60}:\s*',
      caseSensitive: false,
    ).firstMatch(candidate);
    if (preamble != null) {
      return candidate.substring(preamble.end).trim();
    }
    candidate = candidate.replaceFirst(
      RegExp(r'^(?:title|thread title)\s*[:\-—]\s*', caseSensitive: false),
      '',
    );
    if (candidate.isEmpty) continue;
    return candidate;
  }
  return '';
}

bool _looksTruncatedStructured(String value) {
  final trimmed = value.trimLeft();
  return trimmed.startsWith('{') || trimmed.startsWith('"title"');
}

/// Removes reasoning blocks and markup, keeping the reply itself.
String _stripReasoningAndMarkup(String rawContent) {
  var title = rawContent.replaceAll(
    RegExp(
      r'<(?:mm:)?(think|thinking|thought|reasoning)\b[^>]*>.*?</(?:mm:)?\1>',
      caseSensitive: false,
      dotAll: true,
    ),
    '',
  );
  title = title.replaceAll(RegExp(r'<[^>]*>'), '');
  return title.trim();
}

/// Cleans one extracted title: quotes, prefix labels, spacing, trailing
/// punctuation, and the 80-character storage cap.
String _cleanTitle(String rawContent) {
  var title = rawContent;

  // 1. Strip quotes/punctuation first so that ^ anchor matches prefix labels inside quotes
  title = title
      .replaceAll(RegExp(r'^[\u0022\u0027“‘”“‘’]+|[\u0022\u0027”’”“‘’]+$'), '')
      .trim();

  // 2. Strip prefix labels like 'Title:', 'العنوان:', 'Thread Title:'
  title = title
      .replaceAll(
        RegExp(
          r'^\s*(title|thread title|العنوان)\s*[:：-]\s*',
          caseSensitive: false,
        ),
        '',
      )
      .trim();

  // 3. Normalize spaces and strip quotes/punctuation again
  title = title.replaceAll(RegExp(r'\s+'), ' ').trim();
  title = title
      .replaceAll(RegExp(r'^[\u0022\u0027“‘”“‘’]+|[\u0022\u0027”’”“‘’]+$'), '')
      .trim();

  // 4. Trim trailing punctuation
  title = title.replaceAll(RegExp(r'[ .،,؛;:：-]+$'), '').trim();

  if (title.length > _maxStoredTitleLength) {
    title = truncateTitleText(title, _maxStoredTitleLength).trim();
  }
  return title;
}
