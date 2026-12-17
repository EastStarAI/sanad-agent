/// Line-level Markdown syntax safety checks for incremental splitting.
///
/// Owns whole-document fallback reasons and block-boundary classifiers so the
/// splitter state machine can stay focused on finalized-line streaming.
class MarkdownLineSafety {
  const MarkdownLineSafety._();

  static bool isBlank(String content) {
    for (final code in content.codeUnits) {
      if (code != 0x20 && code != 0x09) return false;
    }
    return true;
  }

  static String? unsafeReason(
    String content, {
    required bool allowTrailingOpenLink,
    bool insideList = false,
  }) {
    if (isBlank(content)) return null;
    String body;
    if (insideList) {
      // Indentation, nested list markers, blockquotes, and thematic lines
      // inside a list block remain part of that block; splitting never occurs
      // inside the list. Cross-document inline forms are still rejected below.
      body = content.trimLeft();
      if (body.isEmpty) return null;
    } else {
      // Leading indentation: the locked parser counts 4 columns (spaces or a
      // tab after up to 3 spaces) as an indented code block.
      var leading = 0;
      while (leading < content.length) {
        final code = content.codeUnitAt(leading);
        if (code == 0x20) {
          leading += 1;
          continue;
        }
        if (code == 0x09) {
          return 'tab_indent';
        }
        break;
      }
      if (leading >= 4) {
        return 'indented_code';
      }
      final start = leading.clamp(0, content.length);
      body = content.substring(start);

      if (body.startsWith('>')) {
        return 'blockquote';
      }
    }

    final masked = _maskInlineCode(body);
    if (_opensMultiBlockHtml(masked)) {
      return 'html_or_autolink';
    }
    return _bracketUnsafe(
      masked,
      allowTrailingOpenLink: allowTrailingOpenLink,
    );
  }

  static bool isThematicBreakLine(String content) {
    var leading = 0;
    while (leading < content.length && leading < 4 && content.codeUnitAt(leading) == 0x20) {
      leading += 1;
    }
    if (leading > 3 || leading >= content.length) return false;
    final body = content.substring(leading);
    final compact = body.replaceAll(RegExp(r'[ \t]'), '');
    if (compact.length < 3) return false;
    final marker = compact.codeUnitAt(0);
    if (marker != 0x2A && marker != 0x2D && marker != 0x5F) return false; // '*', '-', '_'
    for (final unit in compact.codeUnits) {
      if (unit != marker) return false;
    }
    return true;
  }

  static bool isSetextUnderline(String content) {
    var leading = 0;
    while (leading < content.length && leading < 4 && content.codeUnitAt(leading) == 0x20) {
      leading += 1;
    }
    if (leading > 3 || leading >= content.length) return false;
    var end = content.length;
    while (end > leading) {
      final code = content.codeUnitAt(end - 1);
      if (code != 0x20 && code != 0x09) break;
      end -= 1;
    }
    if (end == leading) return false;
    final marker = content.codeUnitAt(leading);
    if (marker != 0x3D && marker != 0x2D) return false; // '=', '-'
    for (var index = leading + 1; index < end; index++) {
      if (content.codeUnitAt(index) != marker) return false;
    }
    return true;
  }

  static bool hasFenceMarker(String content) {
    var index = 0;
    while (index < content.length) {
      final code = content.codeUnitAt(index);
      if (code != 0x20 && code != 0x09) break;
      index += 1;
    }
    if (_isFenceRunAt(content, index)) return true;
    if (index >= content.length) return false;
    final marker = content.codeUnitAt(index);
    var cursor = index;
    if (marker == 0x2D || marker == 0x2B || marker == 0x2A) {
      cursor = index + 1;
    } else {
      while (cursor < content.length &&
          cursor - index < 9 &&
          content.codeUnitAt(cursor) >= 0x30 &&
          content.codeUnitAt(cursor) <= 0x39) {
        cursor += 1;
      }
      if (cursor == index || cursor >= content.length) return false;
      final delimiter = content.codeUnitAt(cursor);
      if (delimiter != 0x2E && delimiter != 0x29) return false;
      cursor += 1;
    }
    if (cursor >= content.length) return false;
    final next = content.codeUnitAt(cursor);
    if (next != 0x20 && next != 0x09) return false;
    while (cursor < content.length) {
      final code = content.codeUnitAt(cursor);
      if (code != 0x20 && code != 0x09) break;
      cursor += 1;
    }
    return _isFenceRunAt(content, cursor);
  }

  static const Set<String> _htmlBlockTags = <String>{
    'address',
    'article',
    'aside',
    'base',
    'basefont',
    'blockquote',
    'body',
    'caption',
    'center',
    'col',
    'colgroup',
    'dd',
    'details',
    'dialog',
    'dir',
    'div',
    'dl',
    'dt',
    'fieldset',
    'figcaption',
    'figure',
    'footer',
    'form',
    'frame',
    'frameset',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'head',
    'header',
    'hr',
    'html',
    'iframe',
    'legend',
    'li',
    'link',
    'main',
    'menu',
    'menuitem',
    'nav',
    'noframes',
    'ol',
    'optgroup',
    'option',
    'p',
    'param',
    'pre',
    'script',
    'section',
    'source',
    'style',
    'summary',
    'table',
    'tbody',
    'td',
    'textarea',
    'tfoot',
    'th',
    'thead',
    'title',
    'tr',
    'track',
    'ul',
  };

  static bool _opensMultiBlockHtml(String text) {
    if (!text.startsWith('<')) return false;
    final lower = text.toLowerCase();
    if (lower.startsWith('<!--') || lower.startsWith('<?') || lower.startsWith('<!')) {
      return true;
    }
    var index = 1;
    if (index < text.length && text.codeUnitAt(index) == 0x2F) {
      index += 1;
    }
    final start = index;
    while (index < text.length) {
      final code = text.codeUnitAt(index);
      final isLetter = (code >= 0x41 && code <= 0x5A) || (code >= 0x61 && code <= 0x7A);
      final isDigit = code >= 0x30 && code <= 0x39;
      if (!isLetter && !isDigit) break;
      index += 1;
    }
    if (index == start) return false;
    if (index < text.length) {
      final code = text.codeUnitAt(index);
      final delimiter =
          code == 0x3E || code == 0x2F || code == 0x20 || code == 0x09 || code == 0x0A || code == 0x0D;
      if (!delimiter) return false;
    }
    return _htmlBlockTags.contains(text.substring(start, index).toLowerCase());
  }

  static bool _isFenceRunAt(String content, int index) {
    if (index >= content.length) return false;
    final first = content.codeUnitAt(index);
    if (first != 0x60 && first != 0x7E) return false; // '`' or '~'
    var end = index;
    while (end < content.length && content.codeUnitAt(end) == first) {
      end += 1;
    }
    return end - index >= 3;
  }

  static String _maskInlineCode(String text) {
    final buffer = StringBuffer();
    var index = 0;
    final length = text.length;
    while (index < length) {
      if (text.codeUnitAt(index) == 0x60) {
        var runEnd = index;
        while (runEnd < length && text.codeUnitAt(runEnd) == 0x60) {
          runEnd += 1;
        }
        final runLength = runEnd - index;
        var cursor = runEnd;
        var closeStart = -1;
        while (cursor < length) {
          if (text.codeUnitAt(cursor) == 0x60) {
            var closeEnd = cursor;
            while (closeEnd < length && text.codeUnitAt(closeEnd) == 0x60) {
              closeEnd += 1;
            }
            if (closeEnd - cursor == runLength) {
              closeStart = cursor;
              break;
            }
            cursor = closeEnd;
          } else {
            cursor += 1;
          }
        }
        if (closeStart >= 0) {
          final span = closeStart + runLength - index;
          buffer.write(' ' * span);
          index = closeStart + runLength;
          continue;
        }
      }
      buffer.writeCharCode(text.codeUnitAt(index));
      index += 1;
    }
    return buffer.toString();
  }

  static bool _isEscaped(String text, int index) {
    var backslashes = 0;
    var cursor = index - 1;
    while (cursor >= 0 && text.codeUnitAt(cursor) == 0x5C) {
      backslashes += 1;
      cursor -= 1;
    }
    return backslashes.isOdd;
  }

  static String? _bracketUnsafe(
    String text, {
    required bool allowTrailingOpenLink,
  }) {
    final length = text.length;
    var index = 0;
    while (index < length) {
      if (text.codeUnitAt(index) != 0x5B) {
        index += 1;
        continue;
      }
      if (_isEscaped(text, index)) {
        index += 1;
        continue;
      }
      if (index + 1 < length && text.codeUnitAt(index + 1) == 0x5E) {
        return 'footnote';
      }
      // Find the matching closing bracket without nesting.
      var close = index + 1;
      var nested = false;
      while (close < length) {
        final unit = text.codeUnitAt(close);
        if (unit == 0x5C) {
          close += 2;
          continue;
        }
        if (unit == 0x5B) {
          nested = true;
          break;
        }
        if (unit == 0x5D) {
          break;
        }
        close += 1;
      }
      if (nested) {
        return 'nested_bracket';
      }
      if (close >= length) {
        if (allowTrailingOpenLink) {
          return null;
        }
        return 'unclosed_bracket';
      }
      if (close + 1 >= length) {
        if (allowTrailingOpenLink) {
          return null;
        }
        return 'reference_or_shortcut';
      }
      final next = text.codeUnitAt(close + 1);
      if (next == 0x3A) return 'reference_definition'; // ':'
      if (next == 0x5B) return 'reference_link'; // '['
      if (next == 0x28) {
        // Inline link destination: require the closing ')' on this line.
        var depth = 1;
        var cursor = close + 2;
        var closed = -1;
        while (cursor < length) {
          final unit = text.codeUnitAt(cursor);
          if (unit == 0x5C) {
            cursor += 2;
            continue;
          }
          if (unit == 0x28) {
            depth += 1;
          } else if (unit == 0x29) {
            depth -= 1;
            if (depth == 0) {
              closed = cursor;
              break;
            }
          }
          cursor += 1;
        }
        if (closed < 0) {
          if (allowTrailingOpenLink) {
            return null;
          }
          return 'unclosed_inline_link';
        }
        index = closed + 1;
        continue;
      }
      return 'reference_or_shortcut';
    }
    return null;
  }

  /// Opening fence marker of one line, matching the locked `markdown` parser.
  ///
  /// The splitter and the streamed reveal lookahead share this owner so fence
  /// syntax is classified in exactly one place.
  static MarkdownFenceOpen? fenceOpen(String content) {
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
      for (final unit in info.codeUnits) {
        if (unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029) {
          return null;
        }
      }
    }
    return MarkdownFenceOpen(character, runLength, hasInfo: info.trim().isNotEmpty);
  }

  /// Whether [content] closes [fence] under the locked parser's rule.
  static bool isFenceClose(String content, MarkdownFenceOpen fence) {
    final close = fenceOpen(content);
    if (close == null) return false;
    if (close.character != fence.character) return false;
    if (close.length < fence.length) return false;
    return !close.hasInfo;
  }

  /// Whether an incomplete line could still become a fenced code opener.
  ///
  /// A run of one or two markers can grow into a fence; three or more markers
  /// followed only by info text is already an opener candidate until the line
  /// ends and `fenceOpen` confirms or rejects it.
  static bool startsLikeFencePrefix(String content) {
    var spaces = 0;
    while (spaces < content.length && spaces < 4 && content.codeUnitAt(spaces) == 0x20) {
      spaces += 1;
    }
    if (spaces > 3 || spaces >= content.length) return false;
    final first = content.codeUnitAt(spaces);
    if (first != 0x60 && first != 0x7E) return false;
    var end = spaces;
    while (end < content.length && content.codeUnitAt(end) == first) {
      end += 1;
    }
    final runLength = end - spaces;
    if (runLength < 3) {
      return end == content.length;
    }
    if (first == 0x7E) return true;
    return !content.substring(end).contains('`');
  }

  /// ATX heading line, matching the splitter's block-start owner.
  static bool isAtxHeading(String content) {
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

  /// GFM table delimiter row, matching `markdown` `patterns.tablePattern`.
  static final RegExp _tableDelimiter = RegExp(
    r'^[ ]{0,3}\|?([ \t]*:?\-+:?[ \t]*\|[ \t]*)+([ \t]|[ \t]*:?\-+:?[ \t]*)?$',
  );

  static bool isTableDelimiterRow(String content) => _tableDelimiter.hasMatch(content);

  /// Column count of a delimiter row, mirroring `markdown` `_parseAlignments`.
  static int tableDelimiterColumnCount(String content) {
    var started = false;
    var hitDash = false;
    var columns = 0;
    for (var index = 0; index < content.length; index += 1) {
      final char = content.codeUnitAt(index);
      if (char == 0x20 || char == 0x09 || (!started && char == 0x7C)) {
        continue;
      }
      started = true;
      if (char == 0x3A) {
        continue;
      }
      if (char == 0x7C) {
        columns += 1;
        hitDash = false;
      } else {
        hitDash = true;
      }
    }
    if (hitDash) columns += 1;
    return columns;
  }

  /// Whether [content] contains an unescaped pipe outside inline code.
  static bool containsTablePipe(String content) {
    var index = 0;
    while (index < content.length) {
      final char = content.codeUnitAt(index);
      if (char == 0x5C) {
        index += 2;
        continue;
      }
      if (char == 0x7C) return true;
      index += 1;
    }
    return false;
  }

  /// Column count of a candidate table row, mirroring `markdown` `_parseRow`.
  static int tableRowColumnCount(String content) {
    var index = 0;
    while (index < content.length &&
        (content.codeUnitAt(index) == 0x20 || content.codeUnitAt(index) == 0x09)) {
      index += 1;
    }
    if (index < content.length && content.codeUnitAt(index) == 0x7C) {
      index += 1;
      while (index < content.length &&
          (content.codeUnitAt(index) == 0x20 || content.codeUnitAt(index) == 0x09)) {
        index += 1;
      }
    }
    if (index >= content.length) return 1;
    var cells = 0;
    var indexCursor = index;
    var endedWithPipe = false;
    while (true) {
      if (indexCursor >= content.length) {
        cells += 1;
        break;
      }
      final char = content.codeUnitAt(indexCursor);
      if (char == 0x5C) {
        if (indexCursor == content.length - 1) {
          cells += 1;
          break;
        }
        indexCursor += 2;
        endedWithPipe = false;
        continue;
      }
      if (char == 0x7C) {
        cells += 1;
        indexCursor += 1;
        endedWithPipe = true;
        while (indexCursor < content.length &&
            (content.codeUnitAt(indexCursor) == 0x20 ||
                content.codeUnitAt(indexCursor) == 0x09)) {
          indexCursor += 1;
        }
        if (indexCursor >= content.length) break;
        continue;
      }
      endedWithPipe = false;
      indexCursor += 1;
    }
    if (endedWithPipe && cells == 0) cells = 1;
    return cells;
  }
}

/// Parsed opening fence marker shared by the splitter and reveal lookahead.
class MarkdownFenceOpen {
  const MarkdownFenceOpen(this.character, this.length, {required this.hasInfo});

  final String character;
  final int length;
  final bool hasInfo;
}
