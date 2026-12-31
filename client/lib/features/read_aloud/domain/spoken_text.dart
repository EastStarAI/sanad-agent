// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;

/// One half-open `[start, end)` range of code-unit offsets into the original
/// Markdown source a spoken sentence was taken from.
class SourceRange {
  const SourceRange(this.start, this.end);

  final int start;
  final int end;

  @override
  bool operator ==(Object other) => other is SourceRange && other.start == start && other.end == end;

  @override
  int get hashCode => Object.hash(start, end);

  @override
  String toString() => 'SourceRange($start, $end)';
}

/// One sentence prepared for reading aloud.
class SpokenSentence {
  const SpokenSentence({
    required this.text,
    required this.ranges,
    required this.pauseAfter,
    required this.rangesAreExact,
  });

  /// The plain text to hand to the voice engine, one sentence at a time.
  final String text;

  /// Fragments of the original Markdown this sentence came from, in source
  /// order. Concatenating `source.substring(range.start, range.end)` over
  /// these ranges yields the sentence's words (Markdown punctuation between
  /// fragments is not part of any range when it can be excluded).
  final List<SourceRange> ranges;

  /// True when a longer pause follows this sentence, currently only after a
  /// heading.
  final bool pauseAfter;

  /// False when at least one fragment could not be aligned to the source;
  /// such a fragment carries the smallest enclosing range instead (the
  /// range of its whole block, or of the document when the block itself has
  /// no aligned fragment). This happens for parser-normalized text that
  /// does not appear in the source; see the library comment on
  /// [spokenSentencesFromMarkdown].
  final bool rangesAreExact;

  @override
  String toString() =>
      'SpokenSentence($text, ranges: $ranges, pauseAfter: $pauseAfter, '
      'exact: $rangesAreExact)';
}

/// Turns a reply's Markdown into the sentences to read aloud, in order.
///
/// Uses the same parser settings as the message renderer
/// (`ExtensionSet.gitHubFlavored`, `encodeHtml: false`), so both see the
/// same structure. Read: text, headings, list items, quotes, link names and
/// the header row of a table (cells joined by the comma matching the
/// header's script: `،` for Arabic, `,` otherwise). Not read: code blocks
/// and inline code, web/e-mail addresses, file paths, emoji and other
/// pictographs, formatting marks, table body rows, images, raw HTML and
/// horizontal rules. A sentence left without a letter or a digit is dropped.
///
/// Sentences end at `. ! ? ؟`, the ellipsis, or the end of a paragraph,
/// heading, list item or table header row. A dot inside a number, a version
/// (`v2.0.1`), a one-letter abbreviation, a file name or a time does not end
/// a sentence. Sentences longer than about 250 characters are cut at
/// `، ؛ , ; :` or, failing that, at a space, so the first sound comes early.
/// Numbers, percent signs and currency stay untouched for the voice engine.
///
/// Exact source ranges are recovered by locating every text node in a
/// normalized copy of the source (entities decoded, escapes unescaped,
/// line endings unified) that keeps a map back to the original offsets. A
/// node whose text still cannot be located — parser-normalized text that
/// never appears in the source — gets the smallest enclosing range (its
/// block's range) and marks its sentence [SpokenSentence.rangesAreExact]
/// false.
///
/// The input is untrusted: at most the first 200,000 code units are
/// processed, pathological nesting falls back to plain-text extraction, and
/// this function never throws.
List<SpokenSentence> spokenSentencesFromMarkdown(String markdown) {
  if (markdown.trim().isEmpty) return const <SpokenSentence>[];
  final source = markdown.length > 200000 ? markdown.substring(0, 200000) : markdown;
  try {
    final document = md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    );
    final nodes = document.parseLines(_splitLines(source));
    return _SpokenExtractor(source).run(nodes);
  } catch (_) {
    try {
      return _SpokenExtractor(source).runPlainText();
    } catch (_) {
      return const <SpokenSentence>[];
    }
  }
}

/// Splits on `\n`, `\r\n` and `\r`, mirroring `LineSplitter` (which the
/// renderer feeds to the same parser).
List<String> _splitLines(String source) {
  final lines = <String>[];
  var start = 0;
  var i = 0;
  while (i < source.length) {
    final unit = source.codeUnitAt(i);
    if (unit == 0x0A || unit == 0x0D) {
      lines.add(source.substring(start, i));
      i += (unit == 0x0D && i + 1 < source.length && source.codeUnitAt(i + 1) == 0x0A) ? 2 : 1;
      start = i;
    } else {
      i++;
    }
  }
  if (start < source.length || lines.isEmpty) {
    lines.add(source.substring(start));
  }
  return lines;
}

// ---------------------------------------------------------------------------
// Source normalization for range recovery.
// ---------------------------------------------------------------------------

class _NormalizedSource {
  _NormalizedSource(String source) {
    final buffer = StringBuffer();
    final starts = <int>[];
    final ends = <int>[];
    var i = 0;
    void emit(String text, int start, int end) {
      for (var k = 0; k < text.length; k++) {
        starts.add(start);
        ends.add(end);
      }
      buffer.write(text);
    }

    while (i < source.length) {
      final unit = source.codeUnitAt(i);
      if (unit == 0x0D) {
        // CRLF and CR become LF in the parser's text nodes.
        final next = (i + 1 < source.length && source.codeUnitAt(i + 1) == 0x0A) ? i + 2 : i + 1;
        emit('\n', i, next);
        i = next;
        continue;
      }
      if (unit == 0x5C && i + 1 < source.length && _isAsciiPunctuation(source.codeUnitAt(i + 1))) {
        emit(source[i + 1], i, i + 2);
        i += 2;
        continue;
      }
      if (unit == 0x26) {
        final decoded = _decodeEntityAt(source, i);
        if (decoded != null) {
          emit(decoded.text, i, decoded.end);
          i = decoded.end;
          continue;
        }
      }
      emit(source[i], i, i + 1);
      i++;
    }
    text = buffer.toString();
    startOf = starts;
    endOf = ends;
  }

  late final String text;
  late final List<int> startOf;
  late final List<int> endOf;

  int sourceStart(int normalizedIndex) => startOf[normalizedIndex];
  int sourceEnd(int normalizedIndex) => endOf[normalizedIndex];
}

class _Decoded {
  const _Decoded(this.text, this.end);
  final String text;
  final int end;
}

final RegExp _entityPattern = RegExp(r'&(?:#(\d+)|#[xX]([0-9a-fA-F]+)|([A-Za-z][A-Za-z0-9]{1,31}));');

_Decoded? _decodeEntityAt(String source, int at) {
  final match = _entityPattern.matchAsPrefix(source, at);
  if (match == null) return null;
  String? decoded;
  if (match.group(1) != null) {
    decoded = _charFromCodePoint(int.tryParse(match.group(1)!));
  } else if (match.group(2) != null) {
    decoded = _charFromCodePoint(int.tryParse(match.group(2)!, radix: 16));
  } else {
    decoded = _namedEntities[match.group(3)!];
  }
  if (decoded == null) return null;
  return _Decoded(decoded, match.end);
}

String? _charFromCodePoint(int? codePoint) {
  if (codePoint == null || codePoint <= 0 || codePoint > 0x10FFFF) return null;
  if (codePoint >= 0xD800 && codePoint <= 0xDFFF) return null;
  return String.fromCharCode(codePoint);
}

const Map<String, String> _namedEntities = {
  'amp': '&',
  'lt': '<',
  'gt': '>',
  'quot': '"',
  'apos': "'",
  'nbsp': ' ',
  'copy': '©',
  'reg': '®',
  'trade': '™',
  'hellip': '…',
  'mdash': '—',
  'ndash': '–',
  'lsquo': '‘',
  'rsquo': '’',
  'ldquo': '“',
  'rdquo': '”',
  'laquo': '«',
  'raquo': '»',
  'times': '×',
  'divide': '÷',
  'plusmn': '±',
  'deg': '°',
  'middot': '·',
  'sect': '§',
  'para': '¶',
  'micro': 'µ',
  'cent': '¢',
  'pound': '£',
  'yen': '¥',
  'euro': '€',
  'bull': '•',
  'larr': '←',
  'rarr': '→',
  'uarr': '↑',
  'darr': '↓',
  'harr': '↔',
  'check': '✓',
  'cross': '✗',
  'star': '★',
  'heart': '♥',
};

bool _isAsciiPunctuation(int unit) =>
    (unit >= 0x21 && unit <= 0x2F) ||
    (unit >= 0x3A && unit <= 0x40) ||
    (unit >= 0x5B && unit <= 0x60) ||
    (unit >= 0x7B && unit <= 0x7E);

// ---------------------------------------------------------------------------
// Spoken-stream characters.
// ---------------------------------------------------------------------------

class _Ch {
  _Ch(this.ch, this.start, this.end, {this.exact = true, this.synthetic = false, this.joiner = false});

  String ch;
  int start;
  int end;
  final bool exact;
  final bool synthetic;
  final bool joiner;
}

enum _UnitKind { paragraph, heading, listItem, tableHeader }

class _Unit {
  _Unit(this.kind);
  final _UnitKind kind;
  final List<_Ch> chars = <_Ch>[];
}

// ---------------------------------------------------------------------------
// Extractor: walks the AST iteratively (deep nesting must not overflow the
// stack) and collects spoken characters unit by unit.
// ---------------------------------------------------------------------------

class _Ctx {
  const _Ctx({this.heading = false, this.inHead = false});
  final bool heading;
  final bool inHead;
}

abstract class _Task {}

class _Visit extends _Task {
  _Visit(this.node, this.ctx);
  final md.Node node;
  final _Ctx ctx;
}

class _Ev extends _Task {
  _Ev(this.kind);
  final _EvKind kind;
}

enum _EvKind { startParagraph, startHeading, startListItem, startHeaderRow, endUnit, cellSeparator }

class _SpokenExtractor {
  _SpokenExtractor(this.source) : _normalized = _NormalizedSource(source);

  final String source;
  final _NormalizedSource _normalized;
  int _cursor = 0;
  final List<SpokenSentence> _out = <SpokenSentence>[];
  _Unit? _unit;
  bool _identityPlain = false;

  List<SpokenSentence> runPlainText() {
    _identityPlain = true;
    _startUnit(_UnitKind.paragraph);
    _appendTextNode(source, locatedAtZero: true);
    _flushUnit();
    return _out;
  }

  List<SpokenSentence> run(List<md.Node> nodes) {
    final stack = <_Task>[
      for (final node in nodes.reversed) _Visit(node, const _Ctx()),
    ];
    while (stack.isNotEmpty) {
      final task = stack.removeLast();
      if (task is _Ev) {
        _handleEvent(task.kind);
      } else if (task is _VisitChildren) {
        final children = task.node.children ?? const <md.Node>[];
        for (var i = children.length - 1; i >= 0; i--) {
          stack.add(_Visit(children[i], task.ctx));
        }
      } else if (task is _Visit) {
        _visit(task.node, task.ctx, stack);
      }
    }
    _flushUnit();
    return _out;
  }

  void _visit(md.Node node, _Ctx ctx, List<_Task> stack) {
    if (node is md.Text) {
      if (_unit != null) {
        _appendTextNode(node.text);
      } else {
        _locate(node.text); // Advance past skipped text to stay monotonic.
      }
      return;
    }
    if (node is! md.Element) {
      _locate(node.textContent);
      return;
    }
    final tag = node.tag;
    if (_isSkippedSubtree(node, tag)) {
      _advanceOver(node);
      return;
    }
    if (tag == 'br') {
      if (_unit != null) _unit!.chars.add(_Ch(' ', _cursor, _cursor, synthetic: true));
      return;
    }
    if (tag == 'a' && _isAddressLink(node)) {
      _advanceOver(node);
      return;
    }

    _EvKind? enter;
    var childCtx = ctx;
    var inHead = ctx.inHead;
    if (_isHeadingTag(tag)) {
      enter = _EvKind.startHeading;
      childCtx = _Ctx(heading: true, inHead: inHead);
    } else if (tag == 'p') {
      enter = _EvKind.startParagraph;
    } else if (tag == 'li') {
      enter = _EvKind.startListItem;
    } else if (tag == 'thead') {
      inHead = true;
      childCtx = _Ctx(heading: ctx.heading, inHead: true);
    } else if (tag == 'tr' && ctx.inHead) {
      enter = _EvKind.startHeaderRow;
    } else if (tag == 'th' && ctx.inHead) {
      // Cell separator is emitted on entry, before the cell's text.
      stack.add(_VisitChildren(node, childCtx));
      stack.add(_Ev(_EvKind.cellSeparator));
      return;
    } else if (tag == 'tbody' || tag == 'td') {
      _advanceOver(node);
      return;
    }

    if (enter != null) stack.add(_Ev(_EvKind.endUnit));
    final children = node.children ?? const <md.Node>[];
    for (var i = children.length - 1; i >= 0; i--) {
      stack.add(_Visit(children[i], childCtx));
    }
    if (enter != null) stack.add(_Ev(enter));
  }

  void _handleEvent(_EvKind kind) {
    switch (kind) {
      case _EvKind.startParagraph:
        _startUnit(_UnitKind.paragraph);
      case _EvKind.startHeading:
        _startUnit(_UnitKind.heading);
      case _EvKind.startListItem:
        _startUnit(_UnitKind.listItem);
      case _EvKind.startHeaderRow:
        _startUnit(_UnitKind.tableHeader);
      case _EvKind.endUnit:
        _flushUnit();
      case _EvKind.cellSeparator:
        final unit = _unit;
        if (unit != null && unit.kind == _UnitKind.tableHeader) {
          final hasContent = unit.chars.any((c) => c.ch.trim().isNotEmpty);
          if (hasContent) {
            unit.chars.add(_Ch(',', -1, -1, exact: false, synthetic: true, joiner: true));
            unit.chars.add(_Ch(' ', -1, -1, exact: false, synthetic: true));
          }
        }
    }
  }

  void _advanceOver(md.Node root) {
    final pending = <md.Node>[root];
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      if (node is md.Text) {
        _locate(node.text);
      } else if (node is md.Element) {
        pending.addAll(node.children ?? const <md.Node>[]);
      }
    }
  }

  bool _isSkippedSubtree(md.Element node, String tag) {
    if (tag == 'code' ||
        tag == 'pre' ||
        tag == 'img' ||
        tag == 'input' ||
        tag == 'hr' ||
        tag == 'script' ||
        tag == 'style' ||
        tag == 'section') {
      return true;
    }
    final klass = node.attributes['class'] ?? '';
    if (klass.contains('footnote')) return true;
    return false;
  }

  bool _isAddressLink(md.Element node) {
    final text = node.textContent.trim();
    if (text.isEmpty) return true;
    final href = node.attributes['href'] ?? '';
    if (href.startsWith('#')) return true; // Footnote back-reference/ref.
    if (href.startsWith('mailto:') && text.contains('@')) return true;
    if (text == href) return true;
    return _looksLikeAddress(text);
  }

  bool _isHeadingTag(String tag) =>
      tag.length == 2 &&
      tag.codeUnitAt(0) == 0x68 && // 'h'
      tag.codeUnitAt(1) >= 0x31 &&
      tag.codeUnitAt(1) <= 0x36;

  // -- Units ---------------------------------------------------------------

  void _startUnit(_UnitKind kind) {
    _flushUnit();
    _unit = _Unit(kind);
  }

  void _flushUnit() {
    final unit = _unit;
    _unit = null;
    if (unit == null) return;
    _out.addAll(_sentencesFromUnit(unit));
  }

  // -- Text node handling --------------------------------------------------

  /// Locates [raw] in the normalized source at or after the cursor.
  /// Returns the normalized index, or -1 when it cannot be located.
  int _locate(String raw) {
    if (raw.isEmpty) return _cursor;
    final at = _normalized.text.indexOf(raw, _cursor);
    if (at < 0) return -1;
    _cursor = at + raw.length;
    return at;
  }

  void _appendTextNode(String raw, {bool locatedAtZero = false}) {
    var unit = _unit;
    if (unit == null) {
      _startUnit(_UnitKind.paragraph);
      unit = _unit!;
    }
    final int base;
    final bool exact;
    if (locatedAtZero) {
      // Plain-text fallback: the normalized source is the source itself for
      // mapping purposes via a fresh normalization already done in the ctor.
      final at = _normalized.text.indexOf(raw);
      base = at < 0 ? 0 : at;
      exact = at >= 0;
      if (at >= 0) _cursor = at + raw.length;
    } else {
      final at = _locate(raw);
      base = at;
      exact = at >= 0;
    }

    for (final segment in _keptSegments(raw)) {
      _appendSegment(unit, raw, segment.$1, segment.$2, base, exact);
    }
  }

  void _appendSegment(_Unit unit, String raw, int segStart, int segEnd, int base, bool exact) {
    var offset = segStart;
    while (offset < segEnd) {
      final code = _runeAt(raw, offset);
      final width = code > 0xFFFF ? 2 : 1;
      final rune = String.fromCharCode(code);
      final runeOffset = offset;
      offset += width;
      if (_isPictograph(code)) continue;
      if (code == 0x2A || code == 0x60 || code == 0x7E) continue; // * ` ~
      if (code == 0x5F) {
        // Keep underscores inside words (snake_case); drop edge ones.
        final prev = runeOffset > 0 ? _runeAt(raw, runeOffset - 1) : 0;
        final next = offset < raw.length ? _runeAt(raw, offset) : 0;
        if (!(_isLetterOrDigitRune(prev) && _isLetterOrDigitRune(next))) continue;
      }
      final int start;
      final int end;
      final bool charExact;
      if (_identityPlain) {
        start = runeOffset;
        end = runeOffset + width;
        charExact = true;
      } else if (exact && base >= 0) {
        final normIndex = base + runeOffset;
        start = _normalized.sourceStart(normIndex);
        end = _normalized.sourceEnd(normIndex + width - 1);
        charExact = true;
      } else {
        start = -1;
        end = -1;
        charExact = false;
      }
      unit.chars.add(_Ch(code == 0xA0 ? ' ' : rune, start, end, exact: charExact));
    }
  }

  // -- Range cleanup: kept segments of one text node ------------------------

  List<(int, int)> _keptSegments(String raw) {
    final removed = <(int, int)>[];
    for (final pattern in [_scriptStylePattern, _htmlCommentPattern, _htmlTagPattern]) {
      for (final match in pattern.allMatches(raw)) {
        removed.add((match.start, match.end));
      }
    }
    removed.sort((a, b) => a.$1.compareTo(b.$1));
    final runs = <(int, int)>[];
    var at = 0;
    for (final span in removed) {
      if (span.$1 > at) runs.add((at, span.$1));
      if (span.$2 > at) at = span.$2;
    }
    if (at < raw.length) runs.add((at, raw.length));

    final kept = <(int, int)>[];
    for (final run in runs) {
      _keptRunSegments(raw, run.$1, run.$2, kept);
    }
    return kept;
  }

  void _keptRunSegments(String raw, int start, int end, List<(int, int)> kept) {
    var i = start;
    while (i < end) {
      if (_isSpaceUnit(raw.codeUnitAt(i))) {
        var j = i + 1;
        while (j < end && _isSpaceUnit(raw.codeUnitAt(j))) {
          j++;
        }
        kept.add((i, j));
        i = j;
        continue;
      }
      var j = i + 1;
      while (j < end && !_isSpaceUnit(raw.codeUnitAt(j))) {
        j++;
      }
      // Token [i, j): keep leading/trailing punctuation, classify the core.
      var coreStart = i;
      var coreEnd = j;
      while (coreStart < coreEnd && _isLeadingPunct(raw.codeUnitAt(coreStart))) {
        coreStart++;
      }
      while (coreEnd > coreStart && _isTrailingPunct(raw.codeUnitAt(coreEnd - 1))) {
        coreEnd--;
      }
      final core = raw.substring(coreStart, coreEnd);
      if (core.isNotEmpty && _isDroppedAddressOrPath(core)) {
        if (coreStart > i) kept.add((i, coreStart));
        if (coreEnd < j) kept.add((coreEnd, j));
      } else {
        kept.add((i, j));
      }
      i = j;
    }
  }

  // -- Sentence splitting ---------------------------------------------------

  List<SpokenSentence> _sentencesFromUnit(_Unit unit) {
    final chars = _cleanUnit(unit);
    if (chars.isEmpty) return const <SpokenSentence>[];
    final hasArabic = chars.any((c) => _isArabicRune(c.ch.runes.first));
    for (final c in chars) {
      if (c.joiner) c.ch = hasArabic ? '،' : ',';
    }
    // Assign smallest enclosing ranges to unaligned characters.
    var lo = source.length;
    var hi = 0;
    var anyExact = false;
    for (final c in chars) {
      if (c.exact && !c.synthetic && c.start >= 0) {
        if (!anyExact || c.start < lo) lo = c.start;
        if (!anyExact || c.end > hi) hi = c.end;
        anyExact = true;
      }
    }
    final enclosing = anyExact ? (lo, hi) : (0, source.length);
    for (final c in chars) {
      if (!c.exact && !c.synthetic && c.start < 0) {
        c.start = enclosing.$1;
        c.end = enclosing.$2;
      }
    }

    final slices = <List<_Ch>>[];
    var start = 0;
    var i = 0;
    while (i < chars.length) {
      final termEnd = _terminatorEnd(chars, i);
      if (termEnd != null) {
        slices.add(chars.sublist(start, termEnd));
        start = termEnd;
        i = termEnd;
      } else {
        i++;
      }
    }
    if (start < chars.length) slices.add(chars.sublist(start));

    final sentences = <SpokenSentence>[];
    for (final slice in slices) {
      _addLongCut(slice, sentences);
    }
    if (unit.kind == _UnitKind.heading && sentences.isNotEmpty) {
      final last = sentences.last;
      sentences[sentences.length - 1] = SpokenSentence(
        text: last.text,
        ranges: last.ranges,
        pauseAfter: true,
        rangesAreExact: last.rangesAreExact,
      );
    }
    return sentences;
  }

  void _addLongCut(List<_Ch> slice, List<SpokenSentence> out) {
    var rest = _trimSlice(slice);
    while (rest.isNotEmpty) {
      final sentence = _buildSentence(rest);
      if (rest.length <= 250 || _textOf(rest).length <= 250) {
        if (sentence != null) out.add(sentence);
        return;
      }
      final cut = _longCutIndex(rest);
      final head = _trimSlice(rest.sublist(0, cut));
      final built = _buildSentence(head);
      if (built != null) out.add(built);
      rest = _trimSlice(rest.sublist(cut));
    }
  }

  int _longCutIndex(List<_Ch> chars) {
    // Search by rendered length, tracking boundaries between characters.
    var length = 0;
    var boundary = 0; // number of chars fully within 250 rendered units
    for (var i = 0; i < chars.length; i++) {
      length += chars[i].ch.length;
      if (length <= 250) boundary = i + 1;
    }
    if (boundary == 0) return 1;
    for (var i = boundary - 1; i > 0; i--) {
      final c = chars[i].ch;
      if (c == '،' || c == '؛' || c == ',' || c == ';' || c == ':') return i + 1;
    }
    for (var i = boundary - 1; i > 0; i--) {
      if (chars[i].ch == ' ') return i;
    }
    return boundary;
  }

  SpokenSentence? _buildSentence(List<_Ch> slice) {
    final trimmed = _trimSlice(slice);
    if (trimmed.isEmpty) return null;
    final text = _textOf(trimmed);
    if (!_hasLetterOrDigit(text)) return null;
    final ranges = <SourceRange>[];
    var exact = true;
    for (final c in trimmed) {
      if (c.synthetic || c.joiner) continue;
      if (!c.exact) exact = false;
      if (ranges.isEmpty || c.start > ranges.last.end) {
        ranges.add(SourceRange(c.start, c.end));
      } else if (c.end > ranges.last.end) {
        ranges[ranges.length - 1] = SourceRange(ranges.last.start, c.end);
      }
    }
    if (ranges.isEmpty) ranges.add(SourceRange(0, source.length));
    return SpokenSentence(
      text: text,
      ranges: List.unmodifiable(ranges),
      pauseAfter: false,
      rangesAreExact: exact,
    );
  }

  List<_Ch> _trimSlice(List<_Ch> slice) {
    var a = 0;
    var b = slice.length;
    while (a < b && slice[a].ch.trim().isEmpty) {
      a++;
    }
    while (b > a && slice[b - 1].ch.trim().isEmpty) {
      b--;
    }
    return slice.sublist(a, b);
  }

  String _textOf(List<_Ch> chars) => chars.map((c) => c.ch).join();

  /// If a sentence terminator starts at [i], returns the index just past it
  /// (including trailing closing punctuation), else null.
  int? _terminatorEnd(List<_Ch> chars, int i) {
    final c = chars[i].ch;
    var end = -1;
    if (c == '!' || c == '?' || c == '؟' || c == '…') {
      end = i + 1;
      while (end < chars.length && _isTerminatorChar(chars[end].ch)) {
        end++;
      }
    } else if (c == '.') {
      if (i + 1 < chars.length && chars[i + 1].ch == '.') {
        end = i + 1;
        while (end < chars.length && chars[end].ch == '.') {
          end++;
        }
      } else if (!_isProtectedDot(chars, i)) {
        end = i + 1;
      }
    }
    if (end < 0) return null;
    while (end < chars.length && _isCloser(chars[end].ch)) {
      end++;
    }
    return end;
  }

  bool _isTerminatorChar(String c) => c == '!' || c == '?' || c == '؟' || c == '…' || c == '.';

  bool _isCloser(String c) =>
      c == ')' || c == ']' || c == '}' || c == '"' || c == "'" || c == '»' || c == '›' || c == '”' || c == '’';

  bool _isProtectedDot(List<_Ch> chars, int i) {
    final String? prev = i > 0 ? chars[i - 1].ch : null;
    final String? next = i + 1 < chars.length ? chars[i + 1].ch : null;
    final prevRune = prev == null ? 0 : prev.runes.first;
    final nextRune = next == null ? 0 : next.runes.first;
    final prevAlnum = prev != null && _isLetterOrDigitRune(prevRune);
    final nextAlnum = next != null && _isLetterOrDigitRune(nextRune);
    if (prevAlnum && nextAlnum) return true; // 3.5, v2.0.1, file names.
    if (prev != null && _isLetterRune(prevRune)) {
      // One-letter abbreviation or initial: "e.g.", "J. Smith".
      var j = i - 1;
      var count = 0;
      while (j >= 0 && _isLetterOrDigitRune(chars[j].ch.runes.first)) {
        count++;
        j--;
      }
      if (count == 1) return true;
    }
    return false;
  }

  // -- Unit cleanup ---------------------------------------------------------

  List<_Ch> _cleanUnit(_Unit unit) {
    final out = <_Ch>[];
    for (final c in unit.chars) {
      final rune = c.ch.runes.first;
      if (_isSpaceRune(rune)) {
        if (out.isEmpty) continue;
        if (_isSpaceRune(out.last.ch.runes.first)) continue;
        out.add(_Ch(' ', c.start, c.end, exact: c.exact, synthetic: c.synthetic));
      } else {
        out.add(c);
      }
    }
    while (out.isNotEmpty && _isSpaceRune(out.last.ch.runes.first)) {
      out.removeLast();
    }
    // No space before punctuation left behind by a removal.
    final tightened = <_Ch>[];
    for (var i = 0; i < out.length; i++) {
      final c = out[i];
      if (c.ch == ' ' && i + 1 < out.length && _isTightPunct(out[i + 1].ch)) {
        continue;
      }
      tightened.add(c);
    }
    // No stray empty brackets where something was removed.
    var result = tightened;
    var changed = true;
    while (changed) {
      changed = false;
      for (var i = 0; i + 1 < result.length; i++) {
        final open = result[i].ch;
        final isBracket =
            (open == '(' && result[i + 1].ch == ')') ||
            (open == '[' && result[i + 1].ch == ']') ||
            (open == '{' && result[i + 1].ch == '}');
        if (isBracket) {
          result = <_Ch>[
            ...result.sublist(0, i),
            ...result.sublist(i + 2),
          ];
          changed = true;
          break;
        }
      }
    }
    // Removing brackets can leave double spaces; collapse them again.
    final collapsed = <_Ch>[];
    for (final c in result) {
      if (c.ch == ' ' && (collapsed.isEmpty || collapsed.last.ch == ' ')) {
        continue;
      }
      collapsed.add(c);
    }
    while (collapsed.isNotEmpty && collapsed.last.ch == ' ') {
      collapsed.removeLast();
    }
    return collapsed;
  }

  bool _isTightPunct(String c) =>
      c == '.' ||
      c == ',' ||
      c == '!' ||
      c == '?' ||
      c == '؟' ||
      c == '…' ||
      c == '،' ||
      c == '؛' ||
      c == ':' ||
      c == ';' ||
      c == '%' ||
      c == ')' ||
      c == ']' ||
      c == '}' ||
      c == '»';
}

// Helper task used only to order cell separators before cell children.
class _VisitChildren extends _Task {
  _VisitChildren(this.node, this.ctx);
  final md.Element node;
  final _Ctx ctx;
}

// ---------------------------------------------------------------------------
// Character classification helpers.
// ---------------------------------------------------------------------------

final RegExp _scriptStylePattern = RegExp(
  r'<(script|style)\b[^>]*>.*?</\1\s*>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _htmlCommentPattern = RegExp(r'<!--.*?-->', dotAll: true);
final RegExp _htmlTagPattern = RegExp(r'</?[A-Za-z][^>]*>|<![^>]*>|<\?[^>]*\?>');
final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _emailPattern = RegExp(r'^[^\s@]+@[^\s@]+\.[^\s@]+$');
final RegExp _drivePattern = RegExp(r'^[A-Za-z]:[\\/]');

bool _isPictograph(int rune) {
  if (rune >= 0x1F000 && rune <= 0x1FAFF) return true;
  if (rune >= 0x2600 && rune <= 0x27BF) return true;
  if (rune >= 0x2300 && rune <= 0x23FF) return true;
  if (rune >= 0x2190 && rune <= 0x21FF) return true;
  if (rune >= 0x2B00 && rune <= 0x2BFF) return true;
  if (rune >= 0xFE00 && rune <= 0xFE0F) return true;
  if (rune == 0x200D || rune == 0x20E3) return true;
  if (rune == 0x203C || rune == 0x2049 || rune == 0x2122 || rune == 0x2139) return true;
  return false;
}

bool _isSpaceUnit(int unit) => unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0xA0;

bool _isSpaceRune(int rune) => rune == 0x20 || rune == 0x09 || rune == 0x0A || rune == 0x0D || rune == 0xA0;

bool _isLeadingPunct(int unit) {
  const punct = '([{<"\'`«“‘#*_~';
  return punct.contains(String.fromCharCode(unit));
}

bool _isTrailingPunct(int unit) {
  const punct = '.,;:!?)]}>"\'”’*_~…';
  return punct.contains(String.fromCharCode(unit));
}

bool _looksLikeAddress(String text) => _isDroppedAddressOrPath(text);

bool _isDroppedAddressOrPath(String core) {
  if (core.isEmpty) return false;
  final lower = core.toLowerCase();
  if (lower.contains('://')) return true;
  if (lower.startsWith('www.')) return true;
  if (lower.startsWith('http:') || lower.startsWith('https:') || lower.startsWith('ftp:')) {
    return true;
  }
  if (_emailPattern.hasMatch(core)) return true;
  if (_drivePattern.hasMatch(core)) return true;
  if (core.startsWith('/') && core.length > 1 && _hasLetterOrDigit(core)) return true;
  if (core.startsWith('~/') || core.startsWith('./') || core.startsWith('../')) return true;
  if (core.contains('\\') && _hasLetterOrDigit(core)) return true;
  if (core.contains('/')) {
    final segments = core.split('/');
    if (segments.every((s) => RegExp(r'^\d+$').hasMatch(s))) return false;
    final last = segments.last;
    final dot = last.lastIndexOf('.');
    if (dot > 0 && dot < last.length - 1) return true;
    if (segments.length >= 3) return true;
    final first = segments.first.split(':').first;
    if (first.contains('.') && _hasLetterOrDigit(first)) return true;
  }
  return false;
}

bool _hasLetterOrDigit(String text) => _letterOrDigitPattern.hasMatch(text);

bool _isLetterOrDigitRune(int rune) => _letterOrDigitPattern.hasMatch(String.fromCharCode(rune));

final RegExp _letterPattern = RegExp(r'\p{L}', unicode: true);

bool _isLetterRune(int rune) => _letterPattern.hasMatch(String.fromCharCode(rune));

/// Decodes the rune starting at code-unit [offset] (surrogate-aware).
int _runeAt(String text, int offset) {
  final unit = text.codeUnitAt(offset);
  if (unit >= 0xD800 && unit <= 0xDBFF && offset + 1 < text.length) {
    final low = text.codeUnitAt(offset + 1);
    if (low >= 0xDC00 && low <= 0xDFFF) {
      return 0x10000 + ((unit - 0xD800) << 10) + (low - 0xDC00);
    }
  }
  return unit;
}

bool _isArabicRune(int rune) =>
    (rune >= 0x0600 && rune <= 0x06FF) ||
    (rune >= 0x0750 && rune <= 0x077F) ||
    (rune >= 0xFB50 && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFF);
