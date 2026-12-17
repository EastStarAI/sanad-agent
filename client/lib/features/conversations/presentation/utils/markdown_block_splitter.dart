import 'dart:collection';
import 'dart:convert';

// ignore: depend_on_referenced_packages
import 'package:markdown/markdown.dart' as md;

import 'markdown_line_safety.dart';

/// Parser configuration that participates in parse identity.
///
/// The locked package defaults match `MarkdownBody` used by
/// `AppMarkdownRenderer`: `ExtensionSet.gitHubFlavored`, `encodeHtml: false`,
/// and `softLineBreak: false`.
class MarkdownParserConfig {
  const MarkdownParserConfig({
    this.extensionSetId = 'gitHubFlavored',
    this.encodeHtml = false,
    this.softLineBreak = false,
    this.blockSyntaxIds = const <String>[],
    this.inlineSyntaxIds = const <String>[],
  });

  final String extensionSetId;
  final bool encodeHtml;
  final bool softLineBreak;
  final List<String> blockSyntaxIds;
  final List<String> inlineSyntaxIds;

  String get fingerprint =>
      '$extensionSetId|encodeHtml=$encodeHtml|softLineBreak=$softLineBreak'
      '|block=${blockSyntaxIds.join(',')}|inline=${inlineSyntaxIds.join(',')}';

  @override
  bool operator ==(Object other) => other is MarkdownParserConfig && fingerprint == other.fingerprint;

  @override
  int get hashCode => fingerprint.hashCode;
}

const MarkdownParserConfig defaultMarkdownParserConfig = MarkdownParserConfig();

/// Locked package parse matching `flutter_markdown_plus` `MarkdownBody`.
List<md.Node> parseMarkdownSource(
  String source, {
  MarkdownParserConfig config = defaultMarkdownParserConfig,
}) {
  final document = md.Document(
    extensionSet: md.ExtensionSet.gitHubFlavored,
    encodeHtml: config.encodeHtml,
  );
  final lines = const LineSplitter().convert(source);
  return document.parseLines(lines);
}

/// One committed block in document order.
class MarkdownBlock {
  MarkdownBlock({
    required this.startLine,
    required this.startOffset,
    required this.endOffset,
    required this.source,
    required this.parseSource,
  });

  /// Immutable start line index in the row lineage (occurrence identity).
  final int startLine;

  /// Start offset of the block's first line in the document source.
  final int startOffset;

  /// End offset after the block's last line terminator.
  final int endOffset;

  /// Verbatim document slice including the last line terminator.
  final String source;

  /// Canonical parse input: [source] without its final line terminator.
  ///
  /// A trailing line terminator produces no extra line in `LineSplitter`, so
  /// an unchanged tail that promotes to a committed block keeps an identical
  /// parse source and does not reparse or rebuild. List sources retain a
  /// trailing blank line's terminator so `LineSplitter` preserves that blank
  /// line for tight/loose list parsing.
  final String parseSource;

  /// Verbatim blank-line separator text consumed after the block.
  String separatorAfter = '';
}

enum _PendingKind { none, paragraph, heading, list, fenced }

class _Line {
  _Line({
    required this.content,
    required this.terminator,
    required this.startOffset,
    required this.endOffset,
    required this.lineIndex,
  });

  final String content;
  final String terminator;
  final int startOffset;
  final int endOffset;
  final int lineIndex;

  String get raw => '$content$terminator';
}

class _FenceOpen {
  const _FenceOpen(this.character, this.length, {required this.hasInfo});

  final String character;
  final int length;
  final bool hasInfo;
}

/// Result of one splitter revision.
class MarkdownSplitResult {
  MarkdownSplitResult({
    required List<MarkdownBlock> blocks,
    required this.tailStartLine,
    required this.tailSource,
    required this.tailParseSource,
    required this.fallback,
    required this.fallbackReason,
    required this.visitedLines,
    required this.visitedUnits,
  }) : blocks = UnmodifiableListView<MarkdownBlock>(blocks);

  final UnmodifiableListView<MarkdownBlock> blocks;
  final int tailStartLine;
  final String tailSource;
  final String tailParseSource;
  final bool fallback;
  final String? fallbackReason;
  final int visitedLines;
  final int visitedUnits;
}

/// Conservative finalized-line splitter for assistant Markdown.
///
/// Fast subset: top-level paragraphs (including setext underlines kept in
/// paragraph context), ATX headings, thematic breaks, top-level lists
/// (including loose lists and nested/indented continuation lines), closed
/// fenced code blocks, inline HTML/autolinks inside one block, and pipe table
/// runs bounded by blank lines. Each block commits only at a boundary proven
/// safe against the locked parser baseline; a pending list stays live tail
/// until the next separated block. Fenced code content never triggers unsafe
/// checks. Any unsupported or cross-document construct (multi-block HTML
/// openers, indented code, blockquotes, reference links/definitions,
/// footnotes, list/container fence transitions whose ownership is unproven,
/// etc.) switches the row lineage permanently to whole-document fallback
/// (never plain text).
class MarkdownBlockSplitter {
  final List<MarkdownBlock> _blocks = <MarkdownBlock>[];
  bool _fallback = false;
  String? _fallbackReason;

  /// A paragraph containing a list-ambiguous `-` setext underline committed
  /// on a blank separator; a following list marker must take sticky fallback
  /// instead of splitting the locked parser's list.
  bool _ambiguousSetextBoundaryPending = false;

  int _scanOffset = 0;
  int _lineStartOffset = 0;
  int _lineCounter = 0;
  int _lastVisitedLines = 0;
  int _lastVisitedUnits = 0;
  final StringBuffer _lineBuffer = StringBuffer();
  final List<_Line> _pending = <_Line>[];
  final List<_Line> _pendingListBlanks = <_Line>[];
  _PendingKind _pendingKind = _PendingKind.none;
  _FenceOpen? _fence;

  bool get isFallback => _fallback;

  /// Discards all committed blocks and scanner state.
  void reset() {
    _blocks.clear();
    _fallback = false;
    _fallbackReason = null;
    _ambiguousSetextBoundaryPending = false;
    _scanOffset = 0;
    _lineStartOffset = 0;
    _lineCounter = 0;
    _lastVisitedLines = 0;
    _lastVisitedUnits = 0;
    _lineBuffer.clear();
    _pending.clear();
    _pendingListBlanks.clear();
    _pendingKind = _PendingKind.none;
    _fence = null;
  }

  /// Consumes [source] for the current row lineage.
  ///
  /// When [append] is true the caller proved [source] extends the previous
  /// revision in the same buffer; scanning resumes from the previous cursor so
  /// committed blocks and finalized pending lines are never rescanned.
  MarkdownSplitResult consume(String source, {required bool append}) {
    if (!append) {
      reset();
    } else if (_scanOffset > source.length) {
      reset();
    }
    _lastVisitedLines = 0;
    _lastVisitedUnits = 0;
    if (_fallback) {
      return _fallbackResult(source);
    }

    _scanNewText(source);
    if (_fallback) {
      return _fallbackResult(source);
    }

    // The unfinished trailing line is part of the live tail. It cannot be
    // promoted, but unsafe constructs it already proves switch to fallback on
    // this revision. Complete inline links may still be closing, so a
    // trailing `]` or an unclosed `](` stays pending until the line finalizes.
    if (_lineBuffer.isNotEmpty && _pendingKind != _PendingKind.fenced) {
      final pendingLine = _lineBuffer.toString();
      if (_resolveAmbiguousSetextBoundary(pendingLine)) {
        return _fallbackResult(source);
      }
      final continuesPendingList =
          _pendingListBlanks.isEmpty ||
          _isIndentedListContinuation(pendingLine) ||
          _isListMarkerLine(pendingLine);
      final reason = MarkdownLineSafety.unsafeReason(
        pendingLine,
        allowTrailingOpenLink: true,
        insideList: _pendingKind == _PendingKind.list && continuesPendingList,
      );
      if (reason != null) {
        _triggerFallback(reason);
        return _fallbackResult(source);
      }
    }

    final tailStartOffset = _pending.isNotEmpty ? _pending.first.startOffset : _lineStartOffset;
    final tailStartLine = _pending.isNotEmpty ? _pending.first.lineIndex : _lineCounter;
    final tailSource = tailStartOffset <= source.length ? source.substring(tailStartOffset) : '';
    return MarkdownSplitResult(
      blocks: _blocks,
      tailStartLine: tailStartLine,
      tailSource: tailSource,
      tailParseSource: _parseSourceFor(
        tailSource,
        isList: _pendingKind == _PendingKind.list,
      ),
      fallback: false,
      fallbackReason: null,
      visitedLines: _lastVisitedLines,
      visitedUnits: _lastVisitedUnits,
    );
  }

  MarkdownSplitResult _fallbackResult(String source) {
    return MarkdownSplitResult(
      blocks: const <MarkdownBlock>[],
      tailStartLine: 0,
      tailSource: source,
      tailParseSource: source,
      fallback: true,
      fallbackReason: _fallbackReason,
      visitedLines: _lastVisitedLines,
      visitedUnits: _lastVisitedUnits,
    );
  }

  void _scanNewText(String source) {
    final length = source.length;
    final start = _scanOffset;
    var index = _scanOffset;
    while (index < length && !_fallback) {
      final code = source.codeUnitAt(index);
      if (code == 0x0D) {
        if (index + 1 >= length) {
          // Hold a trailing CR until the next chunk decides CRLF vs bare CR.
          break;
        }
        final terminator = source.codeUnitAt(index + 1) == 0x0A ? '\r\n' : '\r';
        final next = index + terminator.length;
        _finalizeLine(
          content: _lineBuffer.toString(),
          terminator: terminator,
          endOffset: next,
        );
        _lineBuffer.clear();
        index = next;
        continue;
      }
      if (code == 0x0A) {
        _finalizeLine(
          content: _lineBuffer.toString(),
          terminator: '\n',
          endOffset: index + 1,
        );
        _lineBuffer.clear();
        index += 1;
        continue;
      }
      _lineBuffer.writeCharCode(code);
      index += 1;
    }
    _scanOffset = index;
    if (index > start) {
      _lastVisitedUnits += index - start;
    }
  }

  void _finalizeLine({
    required String content,
    required String terminator,
    required int endOffset,
  }) {
    final line = _Line(
      content: content,
      terminator: terminator,
      startOffset: _lineStartOffset,
      endOffset: endOffset,
      lineIndex: _lineCounter,
    );
    _lineCounter += 1;
    _lineStartOffset = endOffset;
    _lastVisitedLines += 1;
    _handleLine(line);
  }

  void _handleLine(_Line line) {
    if (_fallback) return;
    if (_resolveAmbiguousSetextBoundary(line.content)) return;

    if (_pendingKind == _PendingKind.fenced) {
      if (_isFenceClose(line.content, _fence!)) {
        _pending.add(line);
        _commitPendingBlock();
      } else {
        _pending.add(line);
      }
      return;
    }

    if (_pendingKind == _PendingKind.list) {
      _handleListLine(line);
      return;
    }

    if (MarkdownLineSafety.isBlank(line.content)) {
      if (_pendingKind == _PendingKind.paragraph || _pendingKind == _PendingKind.heading) {
        _commitPendingBlock();
      }
      _consumeBlankSeparator(line);
      return;
    }

    switch (_pendingKind) {
      case _PendingKind.none:
        final reason = MarkdownLineSafety.unsafeReason(
          line.content,
          allowTrailingOpenLink: false,
        );
        if (reason != null) {
          _triggerFallback(reason);
          return;
        }
        if (MarkdownLineSafety.isThematicBreakLine(line.content)) {
          _pendingKind = _PendingKind.paragraph;
          _pending.add(line);
          _commitPendingBlock();
          return;
        }
        if (_isListMarkerLine(line.content)) {
          _pendingKind = _PendingKind.list;
          _pending.add(line);
          _pendingListBlanks.clear();
          return;
        }
        final fence = _fenceOpen(line.content);
        if (fence != null) {
          _fence = fence;
          _pendingKind = _PendingKind.fenced;
          _pending.add(line);
          return;
        }
        if (_isAtxHeading(line.content)) {
          _pendingKind = _PendingKind.heading;
          _pending.add(line);
          return;
        }
        _pendingKind = _PendingKind.paragraph;
        _pending.add(line);
        return;
      case _PendingKind.paragraph:
        final reason = MarkdownLineSafety.unsafeReason(
          line.content,
          allowTrailingOpenLink: false,
        );
        if (reason != null) {
          _triggerFallback(reason);
          return;
        }
        if (MarkdownLineSafety.isSetextUnderline(line.content)) {
          _pending.add(line);
          return;
        }
        if (_fenceOpen(line.content) != null ||
            _isAtxHeading(line.content) ||
            MarkdownLineSafety.isThematicBreakLine(line.content) ||
            _listMarkerInterruptsParagraph(line.content)) {
          if (_pendingParagraphContainsListSetextUnderline()) {
            _triggerFallback('setext_list_boundary');
            return;
          }
          _commitPendingBlock();
          _handleLine(line);
          return;
        }
        _pending.add(line);
        return;
      case _PendingKind.heading:
        _commitPendingBlock();
        _handleLine(line);
        return;
      case _PendingKind.list:
      case _PendingKind.fenced:
        return;
    }
  }

  void _handleListLine(_Line line) {
    if (MarkdownLineSafety.isBlank(line.content)) {
      _pendingListBlanks.add(line);
      return;
    }
    if (_pendingListBlanks.isNotEmpty) {
      final continuesList =
          _isIndentedListContinuation(line.content) || _isListMarkerLine(line.content);
      if (!continuesList) {
        final blanks = StringBuffer();
        for (final blank in _pendingListBlanks) {
          blanks.write(blank.raw);
        }
        _commitPendingBlock();
        if (_blocks.isNotEmpty) {
          _blocks.last.separatorAfter += blanks.toString();
        }
        _pendingListBlanks.clear();
        _handleLine(line);
        return;
      }
    }
    if (MarkdownLineSafety.hasFenceMarker(line.content)) {
      _triggerFallback('list_container_transition');
      return;
    }
    final reason = MarkdownLineSafety.unsafeReason(
      line.content,
      allowTrailingOpenLink: false,
      insideList: true,
    );
    if (reason != null) {
      _triggerFallback(reason);
      return;
    }
    if (_pendingListBlanks.isNotEmpty) {
      _pending.addAll(_pendingListBlanks);
      _pendingListBlanks.clear();
    }
    _pending.add(line);
  }

  void _commitPendingBlock() {
    if (_pending.isEmpty) {
      _pendingKind = _PendingKind.none;
      _fence = null;
      return;
    }
    final first = _pending.first;
    final last = _pending.last;
    final raw = StringBuffer();
    for (final line in _pending) {
      raw.write(line.raw);
    }
    final source = raw.toString();
    final ambiguousSetextParagraph =
        _pendingKind == _PendingKind.paragraph &&
        _pendingParagraphContainsListSetextUnderline();
    _blocks.add(
      MarkdownBlock(
        startLine: first.lineIndex,
        startOffset: first.startOffset,
        endOffset: last.endOffset,
        source: source,
        parseSource: _parseSourceFor(
          source,
          isList: _pendingKind == _PendingKind.list,
        ),
      ),
    );
    _pending.clear();
    _pendingKind = _PendingKind.none;
    _fence = null;
    if (ambiguousSetextParagraph) {
      _ambiguousSetextBoundaryPending = true;
    }
  }

  void _consumeBlankSeparator(_Line line) {
    if (_pending.isEmpty) {
      if (_blocks.isNotEmpty) {
        _blocks.last.separatorAfter += line.raw;
      }
    }
  }

  void _triggerFallback(String reason) {
    _fallback = true;
    _fallbackReason = reason;
    _ambiguousSetextBoundaryPending = false;
    _blocks.clear();
    _pending.clear();
    _pendingListBlanks.clear();
    _pendingKind = _PendingKind.none;
    _fence = null;
    _lineBuffer.clear();
  }

  bool _resolveAmbiguousSetextBoundary(String content) {
    if (!_ambiguousSetextBoundaryPending) return false;
    if (MarkdownLineSafety.isBlank(content)) return false;
    if (_isListMarkerLine(content)) {
      _triggerFallback('setext_list_boundary');
      return true;
    }
    _ambiguousSetextBoundaryPending = false;
    return false;
  }

  bool _pendingParagraphContainsListSetextUnderline() {
    for (final line in _pending) {
      if (MarkdownLineSafety.isSetextUnderline(line.content) &&
          _isListMarkerLine(line.content)) {
        return true;
      }
    }
    return false;
  }

  static String _parseSourceFor(String source, {required bool isList}) {
    final stripped = _stripTrailingTerminator(source);
    if (isList &&
        stripped.length < source.length &&
        (stripped.endsWith('\n') || stripped.endsWith('\r'))) {
      // Stripping would collapse a trailing blank line because LineSplitter
      // ignores one final terminator; keep it so list tightness matches.
      return source;
    }
    return stripped;
  }

  static String _stripTrailingTerminator(String source) {
    if (source.endsWith('\r\n')) {
      return source.substring(0, source.length - 2);
    }
    if (source.endsWith('\n') || source.endsWith('\r')) {
      return source.substring(0, source.length - 1);
    }
    return source;
  }

  static String? _listMarkerBody(String content) {
    var leading = 0;
    while (leading < content.length && leading < 4) {
      final code = content.codeUnitAt(leading);
      if (code == 0x20) {
        leading += 1;
        continue;
      }
      if (code == 0x09) return null;
      break;
    }
    if (leading >= 4) return null;
    if (leading >= content.length) return null;
    return content.substring(leading);
  }

  static bool _isListMarkerLine(String content) {
    final body = _listMarkerBody(content);
    return body != null && _startsWithListMarker(body);
  }

  static bool _isIndentedListContinuation(String content) {
    if (content.isEmpty) return false;
    final first = content.codeUnitAt(0);
    return first == 0x20 || first == 0x09;
  }

  static bool _listMarkerInterruptsParagraph(String content) {
    final body = _listMarkerBody(content);
    if (body == null || body.isEmpty) return false;
    final first = body.codeUnitAt(0);
    if (first == 0x2D || first == 0x2B || first == 0x2A) {
      return _startsWithListMarker(body);
    }
    var digits = 0;
    while (digits < body.length &&
        digits < 9 &&
        body.codeUnitAt(digits) >= 0x30 &&
        body.codeUnitAt(digits) <= 0x39) {
      digits += 1;
    }
    if (digits == 0 || digits >= body.length) return false;
    final delimiter = body.codeUnitAt(digits);
    if (delimiter != 0x2E && delimiter != 0x29) return false;
    if (digits + 1 < body.length) {
      final next = body.codeUnitAt(digits + 1);
      if (next != 0x20 && next != 0x09) return false;
    }
    return int.tryParse(body.substring(0, digits)) == 1;
  }

  static bool _startsWithListMarker(String body) {
    if (body.isEmpty) return false;
    final first = body.codeUnitAt(0);
    if (first == 0x2D || first == 0x2B || first == 0x2A) {
      // '-', '+', '*'
      return body.length == 1 || body.codeUnitAt(1) == 0x20 || body.codeUnitAt(1) == 0x09;
    }
    var index = 0;
    while (index < body.length && index < 9 && body.codeUnitAt(index) >= 0x30 && body.codeUnitAt(index) <= 0x39) {
      index += 1;
    }
    if (index == 0 || index >= body.length) return false;
    final delimiter = body.codeUnitAt(index);
    if (delimiter != 0x2E && delimiter != 0x29) return false; // '.' or ')'
    if (index + 1 == body.length) return true;
    final next = body.codeUnitAt(index + 1);
    return next == 0x20 || next == 0x09;
  }

  static _FenceOpen? _fenceOpen(String content) {
    var spaces = 0;
    while (spaces < content.length && spaces < 4 && content.codeUnitAt(spaces) == 0x20) {
      spaces += 1;
    }
    if (spaces > 3 || spaces >= content.length) return null;
    final first = content.codeUnitAt(spaces);
    if (first != 0x60 && first != 0x7E) return null; // '`' or '~'
    var end = spaces;
    while (end < content.length && content.codeUnitAt(end) == first) {
      end += 1;
    }
    final runLength = end - spaces;
    if (runLength < 3) return null;
    final character = String.fromCharCode(first);
    final info = content.substring(end);
    if (first == 0x60) {
      if (info.contains('`')) return null;
    } else {
      // markdown's codeFencePattern uses `.*` for the tilde info group; dot
      // does not match line terminators (\n, \r, U+2028, U+2029).
      for (final unit in info.codeUnits) {
        if (unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029) {
          return null;
        }
      }
    }
    return _FenceOpen(character, runLength, hasInfo: info.trim().isNotEmpty);
  }

  static bool _isFenceClose(String content, _FenceOpen fence) {
    // Mirror markdown's FencedCodeBlockSyntax: a closing fence matches the
    // same codeFencePattern, has no info after Unicode trim(), and its marker
    // starts with the opening marker.
    final close = _fenceOpen(content);
    if (close == null) return false;
    if (close.character != fence.character) return false;
    if (close.length < fence.length) return false;
    return !close.hasInfo;
  }

  static bool _isAtxHeading(String content) {
    var spaces = 0;
    while (spaces < content.length && spaces < 4 && content.codeUnitAt(spaces) == 0x20) {
      spaces += 1;
    }
    if (spaces > 3 || spaces >= content.length) return false;
    var end = spaces;
    while (end < content.length && content.codeUnitAt(end) == 0x23) {
      end += 1;
    }
    final count = end - spaces;
    if (count < 1 || count > 6) return false;
    if (end == content.length) return true;
    final next = content.codeUnitAt(end);
    return next == 0x20 || next == 0x09;
  }
}
