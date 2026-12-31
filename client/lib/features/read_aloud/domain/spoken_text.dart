import 'package:markdown/markdown.dart' as md;
import 'package:sanad_client/features/conversations/domain/markdown_block_splitter.dart';

import 'sentence_cutter.dart';

export 'sentence_cutter.dart' show SpokenPiece, SpokenSentence;

/// Turns a reply's Markdown into spoken sentences, split and parsed
/// exactly like a final reply (same splitter blocks and parser settings),
/// so pieces match the drawn tree. Parser failure returns []. Read/
/// skipped rules: docs/technical/read_aloud.md. Nothing consumes this yet.
List<SpokenSentence> spokenSentencesFromMarkdown(String markdown) {
  if (markdown.trim().isEmpty) return const <SpokenSentence>[];
  try {
    final split = MarkdownBlockSplitter().consume(markdown, append: false);
    final sources = <String>[
      for (final block in split.blocks) block.parseSource,
      if (split.tailSource.isNotEmpty) split.tailParseSource,
    ];
    final sentences = <SpokenSentence>[];
    for (var blockIndex = 0; blockIndex < sources.length; blockIndex++) {
      final ast = parseMarkdownSource(sources[blockIndex]);
      sentences.addAll(_sentencesFromBlock(ast, blockIndex));
    }
    return sentences;
  } catch (_) {
    return const <SpokenSentence>[];
  }
}

/// Iterative collection; every text node is counted, skipped or not.
List<SpokenSentence> _sentencesFromBlock(List<md.Node> ast, int blockIndex) {
  final units = <SpokenUnit>[];
  SpokenUnit? current;
  var textNodeIndex = 0;
  final stack = <void Function()>[];

  SpokenUnit startUnit(SpokenUnitKind kind) {
    current = SpokenUnit(kind);
    units.add(current!);
    return current!;
  }

  void visit(md.Node node, bool inHead, bool skip, bool bare) {
    final tag = node is md.Element ? node.tag : '';
    final skipped =
        skip ||
        tag == 'tbody' ||
        tag == 'td' ||
        _isSkippedTag(tag) ||
        (node is md.Element &&
            ((node.attributes['class'] ?? '').contains('footnote') || (tag == 'a' && _isAddressLink(node))));
    if (node is md.Text) {
      final index = textNodeIndex++;
      // Bare text outside any unit (raw HTML blocks) is counted, not read.
      final unit = current ?? (bare ? startUnit(SpokenUnitKind.paragraph) : null);
      if (!skipped && unit != null) {
        _appendText(unit, node.text, blockIndex, index);
      }
      return;
    }
    if (node is! md.Element) return;
    if (skipped) {
      // Still walked, so skipped text nodes keep their indexes.
      for (final child in (node.children ?? const <md.Node>[]).reversed) {
        stack.add(() => visit(child, inHead, true, bare));
      }
      return;
    }
    if (tag == 'br') {
      current?.chars.add(SpokenChar(' ', synthetic: true));
      return;
    }
    var childInHead = inHead;
    SpokenUnitKind? enter;
    if (tag.length == 2 && tag.codeUnitAt(0) == 0x68 && '123456'.contains(tag[1])) {
      enter = SpokenUnitKind.heading;
    } else if (tag == 'tr' && inHead) {
      enter = SpokenUnitKind.tableHeader;
    } else {
      enter = _enterKinds[tag];
    }
    if (tag == 'thead') childInHead = true;
    final childBare = bare || tag == 'li' || tag == 'blockquote';
    if (tag == 'th' && inHead) {
      final unit = current;
      if (unit != null && unit.kind == SpokenUnitKind.tableHeader && unit.chars.any((c) => c.ch.trim().isNotEmpty)) {
        unit.chars.add(SpokenChar(',', synthetic: true, joiner: true));
        unit.chars.add(SpokenChar(' ', synthetic: true));
      }
    }
    if (enter != null) {
      startUnit(enter);
      stack.add(() => current = null);
    }
    final children = node.children ?? const <md.Node>[];
    for (var i = children.length - 1; i >= 0; i--) {
      final child = children[i];
      stack.add(() => visit(child, childInHead, false, childBare));
    }
  }

  stack.addAll(
    ast.reversed.map(
      (node) =>
          () => visit(node, false, false, false),
    ),
  );
  while (stack.isNotEmpty) {
    stack.removeLast()();
  }
  return <SpokenSentence>[for (final unit in units) ...cutSpokenUnit(unit)];
}

const _enterKinds = <String, SpokenUnitKind>{
  'p': SpokenUnitKind.paragraph,
  'li': SpokenUnitKind.listItem,
};

// Space-delimited tag list, matched as ` tag `.
bool _isSkippedTag(String tag) => ' code pre img input hr script style section '.contains(' $tag ');

bool _isAddressLink(md.Element node) {
  final text = node.textContent.trim();
  if (text.isEmpty) return true;
  final href = node.attributes['href'] ?? '';
  if (href.startsWith('#')) return true;
  if (href.startsWith('mailto:') && text.contains('@')) return true;
  return text == href || _isDroppedAddressOrPath(text);
}

/// Appends a text node's kept characters, offsets inside node text.
void _appendText(SpokenUnit unit, String raw, int blockIndex, int nodeIndex) {
  for (final segment in _keptRanges(raw)) {
    final codes = raw.substring(segment.$1, segment.$2).runes.toList();
    var offset = segment.$1;
    for (var i = 0; i < codes.length; i++) {
      final code = codes[i];
      final at = offset;
      offset += code > 0xFFFF ? 2 : 1;
      if (_isPictograph(code)) continue;
      if (code == 0x2A || code == 0x60 || code == 0x7E) continue; // * ` ~
      if (code == 0x5F && !_insideWord(codes, i)) continue;
      unit.chars.add(
        SpokenChar(
          code == 0xA0 ? ' ' : String.fromCharCode(code),
          blockIndex: blockIndex,
          textNodeIndex: nodeIndex,
          start: at,
          end: offset,
        ),
      );
    }
  }
}

bool _insideWord(List<int> codes, int i) =>
    i > 0 &&
    i + 1 < codes.length &&
    _letterOrDigitPattern.hasMatch(String.fromCharCode(codes[i - 1])) &&
    _letterOrDigitPattern.hasMatch(String.fromCharCode(codes[i + 1]));

final RegExp _htmlPattern = RegExp(
  r'<(script|style)\b[^>]*>.*?</\1\s*>|<!--.*?-->|</?[A-Za-z][^>]*>|<![^>]*>|<\?[^>]*\?>',
  caseSensitive: false,
  dotAll: true,
);
final RegExp _letterOrDigitPattern = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// Subranges surviving HTML stripping and address/path removal.
List<(int, int)> _keptRanges(String raw) {
  final kept = <(int, int)>[];
  var runStart = 0;
  void keepRun(int start, int end) {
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

  for (final match in _htmlPattern.allMatches(raw)) {
    if (match.start > runStart) keepRun(runStart, match.start);
    if (match.end > runStart) runStart = match.end;
  }
  if (runStart < raw.length) keepRun(runStart, raw.length);
  return kept;
}

bool _isDroppedAddressOrPath(String core) {
  final lower = core.toLowerCase();
  if (lower.contains('://') || lower.startsWith('www.')) return true;
  if (lower.startsWith('http:') || lower.startsWith('https:')) return true;
  if (core.contains('@') && core.contains('.')) return true;
  if (RegExp(r'^[A-Za-z]:[\\/]').hasMatch(core)) return true;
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

bool _isSpaceUnit(int unit) => unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0xA0;

bool _isLeadingPunct(int unit) => '([{<"\'`«“‘#*_~'.contains(String.fromCharCode(unit));

bool _isTrailingPunct(int unit) => '.,;:!?)]}>"\'”’*_~…'.contains(String.fromCharCode(unit));

bool _isPictograph(int rune) {
  if (rune >= 0x1F000 && rune <= 0x1FAFF) return true;
  if (rune >= 0x2600 && rune <= 0x27BF) return true;
  if (rune >= 0x2300 && rune <= 0x23FF) return true;
  if (rune >= 0x2190 && rune <= 0x21FF) return true;
  if (rune >= 0x2B00 && rune <= 0x2BFF) return true;
  if (rune >= 0xFE00 && rune <= 0xFE0F) return true;
  return rune == 0x200D || rune == 0x20E3 || rune == 0x203C || rune == 0x2049 || rune == 0x2122 || rune == 0x2139;
}
