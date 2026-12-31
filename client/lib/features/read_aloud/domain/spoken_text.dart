import 'package:markdown/markdown.dart' as md;

import 'sentence_cutter.dart';

export 'sentence_cutter.dart'
    show BlockSpokenText, SpokenRange, SpokenSentence, SpokenUnitKind, SpokenUnitRange, cutBlockText;

List<SpokenSentence> spokenSentencesFromBlocks(List<List<md.Node>> blocks) => [
  for (var i = 0; i < blocks.length; i++) ...cutBlockText(i, spokenTextOfBlock(blocks[i])),
];

BlockSpokenText spokenTextOfBlock(List<md.Node> ast) {
  final buf = StringBuffer();
  final skipped = <SpokenRange>[];
  final units = <SpokenUnitRange>[];
  final stack = <void Function()>[];
  SpokenUnitKind? openKind;
  var openStart = 0;

  void setUnit(SpokenUnitKind? kind) {
    if (openKind != null) units.add((kind: openKind!, start: openStart, end: buf.length));
    openKind = kind;
    openStart = buf.length;
  }

  void appendTracked(String seg, bool markSkipped) {
    buf.write(seg);
    if (markSkipped) skipped.add((start: buf.length - seg.length, end: buf.length));
  }

  void appendText(String raw, bool markSkipped) {
    var i = 0;
    while (i < raw.length) {
      final space = ' \t\n\r\u00A0'.contains(raw[i]);
      var j = i + 1;
      while (j < raw.length && ' \t\n\r\u00A0'.contains(raw[j]) == space) {
        j++;
      }
      if (space) {
        appendTracked(raw.substring(i, j), markSkipped);
        i = j;
        continue;
      }
      final token = raw.substring(i, j);
      if (markSkipped) {
        appendTracked(token, true);
      } else {
        appendTracked(token, false);
        var cs = 0;
        while (cs < token.length && '([{<"\'`«“‘#*_~'.contains(String.fromCharCode(token.codeUnitAt(cs)))) {
          cs++;
        }
        var ce = token.length;
        while (ce > cs && '.,;:!?)]}>"\'”’*_~…'.contains(String.fromCharCode(token.codeUnitAt(ce - 1)))) {
          ce--;
        }
        final tokenStart = buf.length - token.length;
        if (cs < ce && _isDroppedAddressOrPath(token.substring(cs, ce))) {
          skipped.add((start: tokenStart + cs, end: tokenStart + ce));
        } else {
          _markEmoji(token, tokenStart, skipped);
        }
      }
      i = j;
    }
  }

  SpokenUnitKind? enterKind(String tag, bool inHead) {
    if (tag == 'p' || tag == 'li') return SpokenUnitKind.paragraph;
    if (tag == 'tr' && inHead) return SpokenUnitKind.tableHeader;
    if (tag.length == 2 && tag[0] == 'h' && '123456'.contains(tag[1])) return SpokenUnitKind.heading;
    return null;
  }

  void visit(md.Node node, bool inHead, bool skip, int level) {
    if (node is md.Text) {
      final textSkip = skip || level == 0;
      if (!textSkip && openKind == null) setUnit(SpokenUnitKind.paragraph);
      appendText(skip ? node.text : _cleanRaw(node.text), textSkip);
      return;
    }
    if (node is! md.Element) return;
    final tag = node.tag;
    final forcedSkip =
        skip ||
        ' tbody td code pre img input hr script style section '.contains(' $tag ') ||
        (node.attributes['class'] ?? '').contains('footnote');
    if (tag == 'br' && !forcedSkip) buf.write(' ');
    if (!forcedSkip) {
      if (tag == 'th' && inHead && openKind == SpokenUnitKind.tableHeader) {
        final soFar = buf.toString().substring(openStart);
        if (soFar.trim().isNotEmpty) buf.write(_arabicPattern.hasMatch(soFar) ? '، ' : ', ');
      }
      final enter = enterKind(tag, inHead);
      if (enter != null) {
        setUnit(enter);
        stack.add(() => setUnit(null));
      }
    }
    for (final child in (node.children ?? const <md.Node>[]).reversed) {
      stack.add(() => visit(child, inHead || tag == 'thead', forcedSkip, level + 1));
    }
  }

  for (final node in ast.reversed) {
    stack.add(() => visit(node, false, false, 0));
  }
  while (stack.isNotEmpty) {
    stack.removeLast()();
  }
  setUnit(null);
  return (text: buf.toString(), skipped: skipped, units: units);
}

String _cleanRaw(String raw) {
  // Tags stripped in one linear scan; a missing `>` is charged once.
  final buf = StringBuffer();
  var i = 0;
  while (i < raw.length) {
    final lt = raw.indexOf('<', i);
    if (lt < 0) {
      buf.write(raw.substring(i));
      break;
    }
    buf.write(raw.substring(i, lt));
    i = lt;
    var p = i + 1;
    if (p < raw.length && raw.codeUnitAt(p) == 0x2F) p++;
    final cu = p < raw.length ? raw.codeUnitAt(p) : 0;
    if (p >= raw.length ||
        !((cu >= 0x30 && cu <= 0x39) ||
            (cu >= 0x41 && cu <= 0x5A) ||
            (cu >= 0x61 && cu <= 0x7A) ||
            cu == 0x21 ||
            cu == 0x3F)) {
      buf.write('<');
      i++;
      continue;
    }
    final gt = raw.indexOf('>', i + 1);
    if (gt < 0) {
      buf.write(raw.substring(i));
      break;
    }
    i = gt + 1;
  }
  return buf.toString();
}

void _markEmoji(String token, int tokenStart, List<SpokenRange> skipped) {
  if (!token.runes.any((r) => r >= 0x80)) return;
  void add(Pattern p) {
    for (final m in p.allMatches(token)) {
      skipped.add((start: tokenStart + m.start, end: tokenStart + m.end));
    }
  }

  add(RegExp(r'[0-9#*](?:\uFE0F)?\u20E3'));
  add(_pictographPattern);
}

final RegExp _pictographPattern = RegExp(
  r'[\p{Extended_Pictographic}\u200D\u20E3\u2190-\u21FF\uFE00-\uFE0F]+',
  unicode: true,
);
final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);
final RegExp _arabicPattern = RegExp(r'[\u0600-\u06FF\u0750-\u077F\uFB50-\uFDFF\uFE70-\uFEFF]');

bool _isDroppedAddressOrPath(String core) {
  final lower = core.toLowerCase();
  if (lower.contains('://') || lower.startsWith('www.')) return true;
  if (lower.startsWith('http:') || lower.startsWith('https:')) return true;
  if (core.contains('@') && core.contains('.')) return true;
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(core)) return true;
  final parts = core.split('.');
  if (parts.length >= 2) {
    final tld = parts.last.toLowerCase();
    const fileExts =
        ' txt md py js ts sh go rs dart png jpg jpeg gif pdf json yaml yml doc docx csv html htm mp3 mp4 zip gz tar ';
    const tlds = ' com org net io dev ai app co me edu gov info xyz site online tech store blog cloud ';
    final alpha = tld.length >= 2 && tld.codeUnits.every((u) => u >= 0x61 && u <= 0x7A);
    if (!fileExts.contains(' $tld ') &&
        (tlds.contains(' $tld ') || (alpha && (tld.length == 2 || parts.length >= 3)))) {
      return true;
    }
  }
  if (core.startsWith('/') && core.length > 1 && _letterOrDigitPattern.hasMatch(core)) return true;
  if (core.startsWith('~/') || core.startsWith('./') || core.startsWith('../')) return true;
  if (core.contains('\\')) return _letterOrDigitPattern.hasMatch(core);
  if (core.contains('/')) {
    if (core == 'and/or') return false;
    return !core.split('/').every((s) => RegExp(r'^\d+$').hasMatch(s));
  }
  return false;
}
