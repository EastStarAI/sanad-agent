import 'package:markdown/markdown.dart' as md;

import 'sentence_cutter.dart';

export 'sentence_cutter.dart' show SpokenPiece, SpokenSentence;

/// Spoken sentences from the caller's drawn blocks (the renderer's own
/// partition, sticky fallback included), so pieces address drawn nodes.
List<SpokenSentence> spokenSentencesFromBlocks(List<List<md.Node>> blocks) => [
  for (var i = 0; i < blocks.length; i++) ..._sentencesFromBlock(blocks[i], i),
];

List<SpokenSentence> _sentencesFromBlock(List<md.Node> ast, int blockIndex) {
  final units = <SpokenUnit>[];
  SpokenUnit? current;
  var textNodeIndex = 0;
  final stack = <void Function()>[];

  SpokenUnit newUnit(SpokenUnitKind kind) {
    current = (kind: kind, chars: <SpokenChar>[]);
    units.add(current!);
    return current!;
  }

  void visit(md.Node node, bool inHead, bool skip, int level) {
    final tag = node is md.Element ? node.tag : '';
    final skipped =
        skip ||
        tag == 'tbody' ||
        tag == 'td' ||
        ' code pre img input hr script style section '.contains(' $tag ') ||
        (node is md.Element &&
            ((node.attributes['class'] ?? '').contains('footnote') || (tag == 'a' && _isAddressLink(node))));
    if (node is md.Text) {
      final index = textNodeIndex++;
      // Raw top-level text is counted, not read.
      final unit = current ?? (level > 0 ? newUnit(SpokenUnitKind.paragraph) : null);
      if (!skipped && unit != null) {
        _appendText(unit, node.text, blockIndex, index);
      }
      return;
    }
    if (node is! md.Element) return;
    if (tag == 'br' && !skipped) {
      current?.chars.add(syntheticSpace());
      return;
    }

    SpokenUnitKind? enter;
    if (!skipped) {
      if (tag.length == 2 && tag[0] == 'h' && '123456'.contains(tag[1])) {
        enter = SpokenUnitKind.heading;
      } else if (tag == 'tr' && inHead) {
        enter = SpokenUnitKind.tableHeader;
      } else if (tag == 'p') {
        enter = SpokenUnitKind.paragraph;
      } else if (tag == 'li') {
        enter = SpokenUnitKind.listItem;
      }
      if (tag == 'th' && inHead) {
        final unit = current;
        if (unit != null && unit.kind == SpokenUnitKind.tableHeader && unit.chars.any((c) => c.ch != ' ')) {
          unit.chars.add(syntheticSpace(',', true));
          unit.chars.add(syntheticSpace());
        }
      }
      if (enter != null) {
        newUnit(enter);
        stack.add(() => current = null);
      }
    }
    final childInHead = inHead || tag == 'thead';
    for (final child in (node.children ?? const <md.Node>[]).reversed) {
      stack.add(() => visit(child, childInHead, skipped, level + 1));
    }
  }

  for (final node in ast.reversed) {
    stack.add(() => visit(node, false, false, 0));
  }
  while (stack.isNotEmpty) {
    stack.removeLast()();
  }
  return <SpokenSentence>[for (final unit in units) ...cutSpokenUnit(unit)];
}

// By visible label alone: address-like labels skipped, others read.
bool _isAddressLink(md.Element node) {
  final tokens = node.textContent.trim().split(RegExp(r'\s+'));
  if (tokens.length == 1 && tokens.single.isEmpty) return true;
  return tokens.every((token) {
    final (s, e) = _tokenCore(token);
    return s < e && _isDroppedAddressOrPath(token.substring(s, e));
  });
}

void _appendText(SpokenUnit unit, String raw, int blockIndex, int nodeIndex) {
  void appendRun(int start, int end) {
    final codes = raw.substring(start, end).runes.toList();
    var offset = start;
    for (var i = 0; i < codes.length; i++) {
      final code = codes[i];
      final at = offset;
      offset += code > 0xFFFF ? 2 : 1;
      final ch = code == 0xA0 ? ' ' : String.fromCharCode(code);
      if (_pictographPattern.hasMatch(ch)) continue;
      if (code == 0x2A || code == 0x5F || code == 0x60 || code == 0x7E) continue; // * _ ` ~
      unit.chars.add(SpokenChar(ch, blockIndex, nodeIndex, at, offset));
    }
  }

  void keepRun(int start, int end) {
    var at = start;
    for (final match in _tokenPattern.allMatches(raw.substring(start, end))) {
      final tokenStart = start + match.start;
      if (tokenStart > at) appendRun(at, tokenStart);
      final token = match.group(0)!;
      final (coreStart, coreEnd) = _tokenCore(token);
      if (coreStart < coreEnd && _isDroppedAddressOrPath(token.substring(coreStart, coreEnd))) {
        if (coreStart > 0) appendRun(tokenStart, tokenStart + coreStart);
        if (coreEnd < token.length) {
          appendRun(tokenStart + coreEnd, tokenStart + token.length);
        }
      } else {
        appendRun(tokenStart, tokenStart + token.length);
      }
      at = tokenStart + token.length;
    }
    if (at < end) appendRun(at, end);
  }

  var runStart = 0;
  for (final match in _htmlPattern.allMatches(raw)) {
    if (match.start > runStart) keepRun(runStart, match.start);
    if (match.end > runStart) runStart = match.end;
  }
  if (runStart < raw.length) keepRun(runStart, raw.length);
}

(int, int) _tokenCore(String token) {
  final first = _leadingPunctPattern.matchAsPrefix(token)?.end ?? 0;
  final tail = _trailingPunctPattern.firstMatch(token.substring(first));
  return (first, tail == null ? token.length : first + tail.start);
}

final RegExp _htmlPattern = RegExp(
  r'(?s:<(script|style)\b[^>]*>.*?</\1\s*>)|<!--.*?-->|</?[A-Za-z][^>]*>|<![^>]*>|<\?[^>]*\?>|[0-9#*](?:\uFE0F)?\u20E3',
  caseSensitive: false,
);
final RegExp _leadingPunctPattern = RegExp(r"""[([{<"'`«“‘#*_~]+""");
final RegExp _trailingPunctPattern = RegExp(r"""[.,;:!?)\]}>"'”’*_~…]+$""");
final RegExp _pictographPattern = RegExp(
  r'[\p{Extended_Pictographic}\u200D\u20E3\u2190-\u21FF\uFE00-\uFE0F]',
  unicode: true,
);
final RegExp _tokenPattern = RegExp(r'\S+');
final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);

bool _isDroppedAddressOrPath(String core) {
  if (core.isEmpty) return false;
  final lower = core.toLowerCase();
  if (lower.contains('://') || lower.startsWith('www.')) return true;
  if (lower.startsWith('http:') || lower.startsWith('https:')) return true;
  if (core.contains('@') && core.contains('.')) return true;
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(core) || _isBareDomain(core)) return true;
  if (core.startsWith('/') && core.length > 1 && _letterOrDigitPattern.hasMatch(core)) return true;
  if (core.startsWith('~/') || core.startsWith('./') || core.startsWith('../')) return true;
  if (core.contains('\\')) return _letterOrDigitPattern.hasMatch(core);
  if (core.contains('/')) {
    if (core == 'and/or') return false;
    return !core.split('/').every((s) => RegExp(r'^\d+$').hasMatch(s));
  }
  return false;
}

bool _isBareDomain(String core) {
  // Dotted host; file names are not domains.
  final parts = core.split('.');
  if (parts.length < 2) return false;
  final tld = parts.last.toLowerCase();
  const fileExts = ' txt md dart png jpg jpeg gif pdf json yaml yml doc docx csv html htm mp3 mp4 zip gz tar ';
  if (fileExts.contains(' $tld ')) return false;
  const tlds = ' com org net io dev ai app co me edu gov info xyz site online tech store blog cloud ';
  if (tlds.contains(' $tld ')) return true;
  return parts.length >= 3 && tld.length >= 2 && tld.codeUnits.every((u) => u >= 0x61 && u <= 0x7A);
}
