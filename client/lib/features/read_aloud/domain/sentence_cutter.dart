typedef SpokenPiece = ({int blockIndex, int textNodeIndex, int start, int end}); // Offsets in md.Text.text[start..end].

class SpokenSentence {
  SpokenSentence(this.text, this.pieces, this.pauseAfter);
  final String text;
  final List<SpokenPiece> pieces;
  bool pauseAfter;
}

class SpokenChar {
  SpokenChar(
    this.ch, [
    this.blockIndex = -1,
    this.textNodeIndex = -1,
    this.start = -1,
    this.end = -1,
    this.synthetic = false,
    this.joiner = false,
  ]);

  String ch;
  final int blockIndex;
  final int textNodeIndex;
  final int start;
  final int end;
  final bool synthetic;
  final bool joiner;
}

SpokenChar syntheticSpace([String ch = ' ', bool joiner = false]) => SpokenChar(ch, -1, -1, -1, -1, true, joiner);

enum SpokenUnitKind { paragraph, heading, listItem, tableHeader }

typedef SpokenUnit = ({SpokenUnitKind kind, List<SpokenChar> chars});

List<SpokenSentence> cutSpokenUnit(SpokenUnit unit) {
  // Rules: docs/technical/read_aloud.md.
  final chars = _clean(unit.chars);
  if (chars.isEmpty) return const <SpokenSentence>[];
  final joiner = _arabicPattern.hasMatch(chars.map((c) => c.ch).join()) ? '،' : ',';
  for (final c in chars) {
    if (c.joiner) c.ch = joiner;
  }

  final sentences = <SpokenSentence>[];
  void addSentence(int a, int b) {
    while (b > a && chars[b - 1].ch == ' ') {
      b--;
    }
    if (a >= b) return;
    final text = chars.sublist(a, b).map((c) => c.ch).join();
    if (!_letterOrDigitPattern.hasMatch(text)) return;
    final pieces = <SpokenPiece>[];
    for (var i = a; i < b; i++) {
      final c = chars[i];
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
    sentences.add(SpokenSentence(text, List.unmodifiable(pieces), false));
  }

  void emitRange(int a, int b) {
    var pos = a;
    while (pos < b) {
      while (pos < b && chars[pos].ch == ' ') {
        pos++;
      }
      if (pos >= b) return;
      var len = 0, end = b;
      for (var i = pos; i < b; i++) {
        len += chars[i].ch.length;
        if (len > 250) {
          end = i;
          break;
        }
      }
      if (end == b) {
        addSentence(pos, b);
        return;
      }
      var cut = -1;
      var lastSpace = -1;
      for (var j = end - 1; j > pos && cut < 0; j--) {
        if (chars[j].ch == ' ') {
          if (lastSpace < 0) lastSpace = j;
        } else if (_isPreferredCut(chars, j)) {
          cut = j + 1;
        }
      }
      if (cut < 0) cut = lastSpace >= 0 ? lastSpace : end;
      addSentence(pos, cut);
      pos = cut;
    }
  }

  var start = 0;
  for (var i = 0; i < chars.length; i++) {
    final end = _terminatorEnd(chars, i);
    if (end != null) {
      emitRange(start, end);
      start = end;
      i = end - 1;
    }
  }
  if (start < chars.length) emitRange(start, chars.length);
  if (unit.kind == SpokenUnitKind.heading && sentences.isNotEmpty) sentences.last.pauseAfter = true;
  return sentences;
}

bool _isPreferredCut(List<SpokenChar> chars, int i) {
  // Never split times/numbers.
  if (!'،؛,;:'.contains(chars[i].ch)) return false;
  return !(i > 0 &&
      i + 1 < chars.length &&
      _digitPattern.hasMatch(chars[i - 1].ch) &&
      _digitPattern.hasMatch(chars[i + 1].ch));
}

SpokenPiece _piece(SpokenChar c, int start, int end) => (
  blockIndex: c.blockIndex,
  textNodeIndex: c.textNodeIndex,
  start: start,
  end: end,
);

int? _terminatorEnd(List<SpokenChar> chars, int i) {
  final c = chars[i].ch;
  var end = -1;
  if ('!؟?…'.contains(c) || (c == '.' && i + 1 < chars.length && chars[i + 1].ch == '.')) {
    end = i + 1;
    while (end < chars.length && (c == '.' ? chars[end].ch == '.' : '!؟?…'.contains(chars[end].ch))) {
      end++;
    }
  } else if (c == '.' && !_isProtectedDot(chars, i)) {
    end = i + 1;
  }
  if (end < 0) return null;
  while (end < chars.length && _isCloser(chars[end].ch)) {
    end++;
  }
  return end;
}

bool _isCloser(String c) => ')]}"\'»›”’'.contains(c);

bool _isProtectedDot(List<SpokenChar> chars, int i) {
  final prev = i > 0 ? chars[i - 1].ch : '';
  final next = i + 1 < chars.length ? chars[i + 1].ch : '';
  if (_letterOrDigitPattern.hasMatch(prev) && _letterOrDigitPattern.hasMatch(next)) return true; // 3.5, notes.txt
  if (!_letterPattern.hasMatch(prev)) return false;
  // One-letter abbreviation/initial: e.g., J. Smith.
  var j = i - 1;
  while (j >= 0 && _letterOrDigitPattern.hasMatch(chars[j].ch)) {
    j--;
  }
  return i - 1 - j == 1;
}

List<SpokenChar> _clean(List<SpokenChar> chars) {
  // Bracket lookback ≤6 chars: linear.
  const closers = {')': '(', ']': '[', '}': '{'};
  final result = <SpokenChar>[];
  for (var i = 0; i < chars.length; i++) {
    final c = chars[i];
    if (' \t\n\r\u00A0'.contains(c.ch)) {
      if (result.isEmpty || result.last.ch == ' ') continue;
      c.ch = ' '; // Keep the original space so its piece origin survives.
      result.add(c);
      continue;
    }
    if (_isTightPunct(c.ch) && result.isNotEmpty && result.last.ch == ' ') {
      result.removeLast();
    }
    // Glue guard: a removal between word characters leaves one space.
    final separated =
        result.isNotEmpty &&
        !c.synthetic &&
        (c.textNodeIndex != result.last.textNodeIndex || c.start > result.last.end);
    if (separated && _letterOrDigitPattern.hasMatch(result.last.ch) && _letterOrDigitPattern.hasMatch(c.ch)) {
      result.add(syntheticSpace());
    }
    final opener = closers[c.ch];
    if (opener != null) {
      final from = result.length > 6 ? result.length - 6 : 0;
      final tail = result.sublist(from).map((x) => x.ch).join();
      final match = _bracketTailPattern.firstMatch(tail);
      if (match != null && match.group(1) == opener) {
        result.removeRange(from + match.start, result.length);
        continue;
      }
    }
    result.add(c);
  }
  while (result.isNotEmpty && result.last.ch == ' ') {
    result.removeLast();
  }
  return result;
}

bool _isTightPunct(String c) => '.,!?؟…،؛:;%)]}»'.contains(c);

final RegExp _bracketTailPattern = RegExp(r'([(\[{])[\p{L}]{0,5}$', unicode: true);
final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _letterPattern = RegExp(r'\p{L}', unicode: true);
final RegExp _digitPattern = RegExp(r'[0-9\u0660-\u0669\u06F0-\u06F9]');
final RegExp _arabicPattern = RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]');
