typedef SpokenRange = ({int start, int end}); // Offsets in UTF-16 units.

enum SpokenUnitKind { paragraph, heading, tableHeader }

typedef SpokenUnitRange = ({SpokenUnitKind kind, int start, int end});

typedef BlockSpokenText = ({
  String text,
  List<SpokenRange> skipped,
  List<SpokenUnitRange> units,
});

class SpokenSentence {
  SpokenSentence(this.blockIndex, this.start, this.end, this.text, this.pauseAfter);
  final int blockIndex;
  final int start;
  final int end;
  final String text;
  bool pauseAfter;
}

List<SpokenSentence> cutBlockText(int blockIndex, BlockSpokenText block) {
  final text = block.text;
  final skipped = _mergeRanges(<SpokenRange>[
    ...block.skipped,
    ..._bracketRanges(text, block.units, block.skipped),
  ]);
  final sentences = <SpokenSentence>[];
  bool digitBetween(int i) =>
      i > 0 && i + 1 < text.length && _digitPattern.hasMatch(text[i - 1]) && _digitPattern.hasMatch(text[i + 1]);

  void emitRange(int pos, int b) {
    while (pos < b) {
      while (pos < b && _spaces.contains(text[pos])) {
        pos++;
      }
      if (pos >= b) return;
      var end = b;
      if (b - pos > 250) {
        end = pos + 250;
        if (end < b && text.codeUnitAt(end) >= 0xDC00 && text.codeUnitAt(end) <= 0xDFFF) end--;
        var cut = -1, fallback = -1;
        for (var j = end - 1; j > pos; j--) {
          if ('،؛,;:'.contains(text[j]) && !digitBetween(j)) {
            cut = j + 1;
            break;
          }
          if (fallback < 0 && _spaces.contains(text[j]) && !digitBetween(j)) fallback = j;
        }
        end = cut >= 0 ? cut : (fallback >= 0 ? fallback : end);
        if (cut < 0 && fallback >= 0) {
          var rest = end;
          while (rest < b && _spaces.contains(text[rest])) {
            rest++;
          }
          if (rest > end + 1 && b - rest <= 250) end = b;
        }
      }
      var s = pos, e2 = end;
      while (e2 > s && _spaces.contains(text[e2 - 1])) {
        e2--;
      }
      if (s < e2) {
        final spoken = _spokenText(text, skipped, s, e2);
        if (_letterOrDigitPattern.hasMatch(spoken)) sentences.add(SpokenSentence(blockIndex, s, e2, spoken, false));
      }
      pos = end;
    }
  }

  for (final unit in block.units) {
    var pos = unit.start, i = unit.start;
    while (i < unit.end) {
      final end = _terminatorEnd(text, i, unit.end);
      if (end != null) {
        emitRange(pos, end);
        pos = end;
        i = end;
      } else {
        i++;
      }
    }
    if (pos < unit.end) emitRange(pos, unit.end);
    if (unit.kind == SpokenUnitKind.heading && sentences.isNotEmpty && sentences.last.start >= unit.start) {
      sentences.last.pauseAfter = true;
    }
  }
  return sentences;
}

String _spokenText(String text, List<SpokenRange> skipped, int s, int e) {
  // One space where a removal fell between words.
  final buf = StringBuffer();
  var lastChar = '';
  void addPart(String part) {
    if (part.isEmpty) return;
    if (lastChar.isNotEmpty && _letterOrDigitPattern.hasMatch(lastChar) && _letterOrDigitPattern.hasMatch(part[0])) {
      buf.write(' ');
    }
    buf.write(part);
    lastChar = part[part.length - 1];
  }

  for (final r in skipped) {
    if (r.end <= s) continue;
    if (r.start >= e) break;
    addPart(text.substring(s, r.start < s ? s : r.start));
    s = r.end < e ? r.end : e;
  }
  addPart(text.substring(s, e));
  return buf.toString().replaceAll(_spaceRun, ' ').replaceAll(_tightRun, r'$1').trim();
}

List<SpokenRange> _bracketRanges(String text, List<SpokenUnitRange> units, List<SpokenRange> merged) {
  final ranges = <SpokenRange>[];
  var ri = 0;
  for (final unit in units) {
    final pos = <int>[], letters = <int>[], hasSkip = <bool>[];
    for (var i = unit.start; i < unit.end; i++) {
      while (ri < merged.length && merged[ri].end <= i) {
        ri++;
      }
      final skippedHere = ri < merged.length && merged[ri].start <= i;
      final ch = text[i];
      if ('([{'.contains(ch)) {
        pos.add(i);
        letters.add(0);
        hasSkip.add(false);
        continue;
      }
      if (pos.isNotEmpty && _openForCloser[ch] == text[pos.last]) {
        final openPos = pos.removeLast();
        final childLetters = letters.removeLast();
        final childSkip = hasSkip.removeLast();
        final qualifies = childSkip && childLetters <= 5;
        if (qualifies) ranges.add((start: openPos, end: i + 1));
        if (pos.isNotEmpty) {
          hasSkip[hasSkip.length - 1] = hasSkip.last || childSkip;
          if (!qualifies) letters[letters.length - 1] += childLetters;
        }
        continue;
      }
      if (pos.isEmpty) continue;
      if (skippedHere) {
        hasSkip[hasSkip.length - 1] = true;
      } else {
        final cu = ch.codeUnitAt(0);
        if (cu >= 0x80 ? _letterPattern.hasMatch(ch) : (cu >= 0x41 && cu <= 0x5A) || (cu >= 0x61 && cu <= 0x7A)) {
          letters[letters.length - 1]++;
        }
      }
    }
  }
  return ranges;
}

List<SpokenRange> _mergeRanges(List<SpokenRange> ranges) {
  final sorted = <SpokenRange>[...ranges]..sort((a, b) => a.start - b.start);
  final out = <SpokenRange>[];
  for (final r in sorted) {
    if (out.isNotEmpty && r.start <= out.last.end) {
      if (r.end > out.last.end) out[out.length - 1] = (start: out.last.start, end: r.end);
    } else {
      out.add(r);
    }
  }
  return out;
}

int? _terminatorEnd(String text, int i, int limit) {
  final c = text[i];
  var end = -1;
  if ('!؟?…'.contains(c) || (c == '.' && i + 1 < limit && text[i + 1] == '.')) {
    end = i + 1;
    while (end < limit && (c == '.' ? text[end] == '.' : '!؟?…'.contains(text[end]))) {
      end++;
    }
  } else if (c == '.') {
    // Protected: numbers, versions, file names, abbreviations.
    final prev = i > 0 ? text[i - 1] : '';
    final next = i + 1 < text.length ? text[i + 1] : '';
    final protectedDot =
        (_letterOrDigitPattern.hasMatch(prev) && _letterOrDigitPattern.hasMatch(next)) ||
        (_letterPattern.hasMatch(prev) && (i < 2 || !_letterOrDigitPattern.hasMatch(text[i - 2])));
    if (!protectedDot) end = i + 1;
  }
  if (end < 0) return null;
  while (end < limit && _openForCloser.containsKey(text[end])) {
    end++;
  }
  return end;
}

const _spaces = ' \t\n\r\u00A0';
const _openForCloser = {')': '(', ']': '[', '}': '{'};

final RegExp _spaceRun = RegExp(r'[ \t\n\r\u00A0]+');
final RegExp _tightRun = RegExp(r' +([.,!?؟…،؛:;%\)\]}»])');
final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _letterPattern = RegExp(r'\p{L}', unicode: true);
final RegExp _digitPattern = RegExp(r'[0-9\u0660-\u0669\u06F0-\u06F9]');
