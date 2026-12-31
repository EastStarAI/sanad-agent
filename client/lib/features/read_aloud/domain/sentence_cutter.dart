// Offsets inside block text node `textNodeIndex` (all counted): `md.Text.text[start..end]`.
typedef SpokenPiece = ({int blockIndex, int textNodeIndex, int start, int end});

/// One sentence for the voice engine; [pauseAfter] marks heading ends.
class SpokenSentence {
  const SpokenSentence(this.text, this.pieces, this.pauseAfter);
  final String text;
  final List<SpokenPiece> pieces;
  final bool pauseAfter;
}

/// One spoken character with its origin; synthetic ones carry none.
class SpokenChar {
  SpokenChar(
    this.ch, {
    this.blockIndex = -1,
    this.textNodeIndex = -1,
    this.start = -1,
    this.end = -1,
    this.synthetic = false,
    this.joiner = false,
  });

  String ch;
  final int blockIndex;
  final int textNodeIndex;
  final int start;
  final int end;
  final bool synthetic;
  final bool joiner;
}

enum SpokenUnitKind { paragraph, heading, listItem, tableHeader }

/// Spoken characters of one paragraph, heading, list item or header row.
class SpokenUnit {
  SpokenUnit(this.kind);
  final SpokenUnitKind kind;
  final List<SpokenChar> chars = <SpokenChar>[];
}

/// Cuts [unit] into sentences (see docs/technical/read_aloud.md for the
/// boundary rules); overlong ones are cut near 250 characters.
List<SpokenSentence> cutSpokenUnit(SpokenUnit unit) {
  final chars = _clean(unit.chars);
  if (chars.isEmpty) return const <SpokenSentence>[];
  final joiner = chars.any((c) => _isArabicRune(c.ch.runes.first)) ? '،' : ',';
  for (final c in chars) {
    if (c.joiner) c.ch = joiner;
  }

  final slices = <List<SpokenChar>>[];
  var start = 0;
  for (var i = 0; i < chars.length; i++) {
    final end = _terminatorEnd(chars, i);
    if (end != null) {
      slices.add(chars.sublist(start, end));
      start = end;
      i = end - 1;
    }
  }
  if (start < chars.length) slices.add(chars.sublist(start));

  final sentences = <SpokenSentence>[];
  for (final slice in slices) {
    var rest = _trim(slice);
    while (rest.isNotEmpty) {
      if (rest.map((c) => c.ch).join().length <= 250) {
        final sentence = _build(rest);
        if (sentence != null) sentences.add(sentence);
        break;
      }
      final cut = _longCutIndex(rest);
      final head = _build(_trim(rest.sublist(0, cut)));
      if (head != null) sentences.add(head);
      rest = _trim(rest.sublist(cut));
    }
  }
  if (unit.kind == SpokenUnitKind.heading && sentences.isNotEmpty) {
    final last = sentences.last;
    sentences[sentences.length - 1] = SpokenSentence(last.text, last.pieces, true);
  }
  return sentences;
}

/// Preferred cut index within the first 250 rendered characters.
int _longCutIndex(List<SpokenChar> chars) {
  var length = 0;
  var boundary = 0;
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

SpokenSentence? _build(List<SpokenChar> slice) {
  final trimmed = _trim(slice);
  if (trimmed.isEmpty) return null;
  final text = trimmed.map((c) => c.ch).join();
  if (!_letterOrDigitPattern.hasMatch(text)) return null;
  final pieces = <SpokenPiece>[];
  for (final c in trimmed) {
    if (c.synthetic) continue;
    final last = pieces.isEmpty ? null : pieces.last;
    if (last != null &&
        last.blockIndex == c.blockIndex &&
        last.textNodeIndex == c.textNodeIndex &&
        c.start <= last.end) {
      if (c.end > last.end) pieces[pieces.length - 1] = _piece(c, last.start, c.end);
    } else {
      pieces.add(_piece(c, c.start, c.end));
    }
  }
  return SpokenSentence(text, List.unmodifiable(pieces), false);
}

List<SpokenChar> _trim(List<SpokenChar> slice) {
  final first = slice.indexWhere((c) => c.ch.trim().isNotEmpty);
  if (first < 0) return const <SpokenChar>[];
  final last = slice.lastIndexWhere((c) => c.ch.trim().isNotEmpty);
  return slice.sublist(first, last + 1);
}

SpokenPiece _piece(SpokenChar c, int start, int end) => (
  blockIndex: c.blockIndex,
  textNodeIndex: c.textNodeIndex,
  start: start,
  end: end,
);

/// Index just past a sentence terminator starting at [i] (including
/// trailing closers), or null when no terminator starts there.
int? _terminatorEnd(List<SpokenChar> chars, int i) {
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

bool _isTerminatorChar(String c) => '!؟?…'.contains(c) || c == '.';

bool _isCloser(String c) => ')]}"\'»›”’'.contains(c);

bool _isProtectedDot(List<SpokenChar> chars, int i) {
  final prev = i > 0 ? chars[i - 1].ch : null;
  final next = i + 1 < chars.length ? chars[i + 1].ch : null;
  if (prev != null && next != null && _letterOrDigitPattern.hasMatch(prev) && _letterOrDigitPattern.hasMatch(next)) {
    return true; // 3.5, v2.0.1, file names.
  }
  if (prev != null && _letterPattern.hasMatch(prev)) {
    // One-letter abbreviation or initial: "e.g.", "J. Smith".
    var count = 0;
    var j = i - 1;
    while (j >= 0 && _letterOrDigitPattern.hasMatch(chars[j].ch)) {
      count++;
      j--;
    }
    if (count == 1) return true;
  }
  return false;
}

/// Collapses whitespace, drops space before punctuation and stray
/// empty brackets, and trims the ends.
List<SpokenChar> _clean(List<SpokenChar> chars) {
  final result = <SpokenChar>[];
  for (var i = 0; i < chars.length; i++) {
    final c = chars[i];
    if (!_isSpaceRune(c.ch.runes.first)) {
      result.add(c);
      continue;
    }
    if (result.isEmpty || result.last.ch == ' ') continue;
    var j = i + 1;
    while (j < chars.length && _isSpaceRune(chars[j].ch.runes.first)) {
      j++;
    }
    if (j < chars.length && _isTightPunct(chars[j].ch)) continue;
    c.ch = ' '; // Keep the original space so its piece origin survives.
    result.add(c);
  }
  const pairs = {'(': ')', '[': ']', '{': '}'};
  for (var i = 0; i + 1 < result.length;) {
    final empty = pairs[result[i].ch] == result[i + 1].ch;
    if (empty) {
      result.removeAt(i);
      result.removeAt(i);
    } else {
      i++;
    }
  }
  final collapsed = <SpokenChar>[];
  for (final c in result) {
    if (c.ch == ' ' && (collapsed.isEmpty || collapsed.last.ch == ' ')) continue;
    collapsed.add(c);
  }
  while (collapsed.isNotEmpty && collapsed.last.ch == ' ') {
    collapsed.removeLast();
  }
  return collapsed;
}

bool _isTightPunct(String c) => '.,!?؟…،؛:;%)]}»'.contains(c);

final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _letterPattern = RegExp(r'\p{L}', unicode: true);

bool _isSpaceRune(int rune) => rune == 0x20 || rune == 0x09 || rune == 0x0A || rune == 0x0D || rune == 0xA0;

bool _isArabicRune(int rune) =>
    (rune >= 0x0600 && rune <= 0x06FF) ||
    (rune >= 0x0750 && rune <= 0x077F) ||
    (rune >= 0xFB50 && rune <= 0xFDFF) ||
    (rune >= 0xFE70 && rune <= 0xFEFF);
